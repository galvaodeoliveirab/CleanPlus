import Foundation

/// "Receitas": instruções por app para os que têm atualizador próprio.
/// Vêm embutidas no Atualizador e também podem ser criadas pelo usuário em
/// ~/Library/Application Support/Atualizador/receitas.json (mesmo formato).
struct Recipe: Codable, Sendable {
    /// json | github | gerenciado
    enum Kind: String, Codable, Sendable { case json, github, gerenciado }

    let bundleID: String
    let type: Kind
    var note: String?

    // type = json
    /// URL que responde um JSON com a versão
    var url: String?
    /// Caminho até a versão no JSON, ex.: "version" ou "data.latest.version"
    var version: String?
    /// Campo com outra URL de JSON a seguir antes de ler os arquivos (opcional)
    var follow: String?
    /// Caminho até a lista de arquivos e chaves dentro de cada um
    var files: String?
    var fileURL: String?
    var fileSHA256: String?
    /// Caminho direto até a URL de download (alternativa a `files`)
    var download: String?
    /// Modelo de URL: {version}, {arch}
    var downloadTemplate: String?
    /// Nome da arquitetura no link: {"x86_64": "x64", "arm64": "arm64"}
    var arch: [String: String]?

    // type = github
    /// "dono/repositorio"
    var repo: String?
    /// Expressão regular para escolher o arquivo do release (opcional)
    var asset: String?
}

enum RecipeSource {
    /// Receitas que já vêm com o Atualizador
    static let builtIn: [Recipe] = [
        Recipe(
            bundleID: "com.westbridge.stremio5-mac", type: .json,
            note: "Usa o servidor de atualização do próprio Stremio",
            url: "https://www.strem.io/updater/check?product=stremio-shell-macos",
            version: "version", follow: "versionDesc",
            files: "files", fileURL: "url", fileSHA256: "checksum",
            downloadTemplate: "https://dl.strem.io/stremio-shell-macos/v{version}/Stremio_{arch}.dmg",
            arch: ["x86_64": "x64", "arm64": "arm64"]
        ),
        Recipe(bundleID: "com.microsoft.teams2", type: .gerenciado,
               note: "Atualiza sozinho (Microsoft AutoUpdate)"),
        Recipe(bundleID: "com.logi.optionsplus", type: .gerenciado,
               note: "Atualiza sozinho (atualizador da Logitech)"),
        Recipe(bundleID: "com.logi.pluginservice", type: .gerenciado,
               note: "Atualizado junto com o Logi Options+"),
    ]

    static var userFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Atualizador/receitas.json")
    }

    /// Receitas do usuário têm prioridade sobre as embutidas
    static func recipe(for bundleID: String) -> Recipe? {
        let user = (try? Data(contentsOf: userFile)).flatMap { try? JSONDecoder().decode([Recipe].self, from: $0) } ?? []
        return user.first { $0.bundleID == bundleID } ?? builtIn.first { $0.bundleID == bundleID }
    }

    /// Cria o arquivo de receitas do usuário com um exemplo, se ainda não existir
    static func ensureUserFile() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: userFile.path) else { return }
        try? fm.createDirectory(at: userFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let example = """
        [
          {
            "bundleID": "com.exemplo.MeuApp",
            "type": "github",
            "repo": "dono/repositorio",
            "asset": "mac.*\\\\.dmg$",
            "note": "Exemplo: troque pelos dados do app (ou peça para o Claude criar)"
          }
        ]
        """
        try? example.write(to: userFile, atomically: true, encoding: .utf8)
    }

    enum Result {
        case version(AvailableVersion)
        case managed(String)
    }

    static func check(_ app: InstalledApp, recipe: Recipe) async throws -> Result? {
        switch recipe.type {
        case .gerenciado:
            return .managed(recipe.note ?? "Atualiza sozinho")
        case .json:
            return try await checkJSON(app, recipe).map(Result.version)
        case .github:
            return try await checkGitHub(app, recipe).map(Result.version)
        }
    }

    private static var archKey: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }

    private static func fetchJSON(_ url: URL) async throws -> Any {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Atualizador/0.3", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONSerialization.jsonObject(with: data)
    }

    /// Lê "a.b.0.c" dentro de um JSON
    static func value(_ json: Any, at path: String) -> Any? {
        var cur: Any? = json
        for part in path.split(separator: ".") {
            if let i = Int(part), let arr = cur as? [Any] { cur = i < arr.count ? arr[i] : nil }
            else { cur = (cur as? [String: Any])?[String(part)] }
        }
        return cur
    }

    private static func checkJSON(_ app: InstalledApp, _ r: Recipe) async throws -> AvailableVersion? {
        guard let s = r.url, let url = URL(string: s), let vPath = r.version else { return nil }
        var json = try await fetchJSON(url)
        guard let version = value(json, at: vPath) as? String else { return nil }

        if let follow = r.follow, let next = value(json, at: follow) as? String, let u = URL(string: next) {
            json = try await fetchJSON(u)
        }

        let archName = r.arch?[archKey]
        var download: URL?
        var sha: String?

        if let filesPath = r.files, let list = value(json, at: filesPath) as? [[String: Any]] {
            let urlKey = r.fileURL ?? "url"
            // só aceita arquivo da arquitetura certa (ou sem arquitetura no nome)
            let pick = list.first { f in
                guard let u = f[urlKey] as? String else { return false }
                if let archName { return u.contains(archName) }
                return true
            }
            if let pick, let u = pick[urlKey] as? String {
                download = URL(string: u)
                if let k = r.fileSHA256 { sha = pick[k] as? String }
            }
        }
        if download == nil, let d = r.download, let u = value(json, at: d) as? String {
            download = URL(string: u)
        }
        if download == nil, let t = r.downloadTemplate {
            let filled = t.replacingOccurrences(of: "{version}", with: version)
                .replacingOccurrences(of: "{arch}", with: archName ?? "")
            download = URL(string: filled)
        }

        let order = VersionComparator.compare(version, app.shortVersion)
        return AvailableVersion(
            version: version, source: .recipe, isNewer: order == .orderedDescending,
            downloadURL: download, sha256: sha, isOlder: order == .orderedAscending
        )
    }

    private static func checkGitHub(_ app: InstalledApp, _ r: Recipe) async throws -> AvailableVersion? {
        guard let repo = r.repo, let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return nil }
        let json = try await fetchJSON(url)
        guard let tag = value(json, at: "tag_name") as? String else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag

        let assets = (value(json, at: "assets") as? [[String: Any]]) ?? []
        let regex = r.asset.flatMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
        let archName = r.arch?[archKey]
        let pick = assets.first { a in
            guard let name = a["name"] as? String else { return false }
            if let regex, regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) == nil { return false }
            if let archName, !name.contains(archName) { return false }
            return regex != nil || name.hasSuffix(".dmg") || name.hasSuffix(".zip")
        }
        // GitHub publica o SHA-256 dos arquivos no campo "digest" ("sha256:...")
        var sha: String?
        if let d = pick?["digest"] as? String, d.hasPrefix("sha256:") { sha = String(d.dropFirst(7)) }

        let order = VersionComparator.compare(version, app.shortVersion)
        return AvailableVersion(
            version: version, source: .recipe, isNewer: order == .orderedDescending,
            downloadURL: (pick?["browser_download_url"] as? String).flatMap(URL.init(string:)),
            pageURL: (value(json, at: "html_url") as? String).flatMap(URL.init(string:)),
            sha256: sha, isOlder: order == .orderedAscending
        )
    }
}
