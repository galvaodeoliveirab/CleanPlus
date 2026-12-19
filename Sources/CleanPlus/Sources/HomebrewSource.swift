import Foundation

/// Usa o catálogo público do Homebrew Cask (formulae.brew.sh) como base de versões.
/// Não precisa ter o Homebrew instalado.
actor HomebrewSource {
    struct Cask: Sendable {
        let token: String
        let version: String
        let url: URL?
        let homepage: URL?
        let sha256: String?
        /// Caminhos que o app deixa no sistema (listas "zap" e "uninstall delete")
        var cleanupPaths: [String] = []
        /// Pastas a remover só se estiverem vazias (instrução "rmdir")
        var rmdirPaths: [String] = []
        /// Serviços launchd do app
        var launchdLabels: [String] = []
        /// Recibos de instalação .pkg
        var pkgIDs: [String] = []
        /// Identificadores (bundle IDs) que o cask menciona: "quit", "pkgutil" e caminhos de limpeza
        var knownIDs: Set<String> = []

        /// O cask achado pelo NOME é mesmo deste app? Se o cask cita identificadores
        /// e nenhum é o do app, é outro app com o mesmo nome (ex.: dois "SmoothScroll").
        func matches(_ app: InstalledApp) -> Bool {
            let id = app.bundleID.lowercased()
            if knownIDs.isEmpty || knownIDs.contains(id) { return true }
            return cleanupPaths.contains { $0.lowercased().contains(id) }
        }
    }

    static let shared = HomebrewSource()

    private let apiURL = URL(string: "https://formulae.brew.sh/api/cask.json")!
    private let cacheMaxAge: TimeInterval = 6 * 60 * 60

    private var byAppName: [String: Cask] = [:]
    private var byBundleID: [String: Cask] = [:]
    private var loadedAt: Date?
    private var loadTask: Task<Void, Error>?

    private var cacheFile: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Atualizador", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cask.json")
    }

    /// Cask correspondente ao app (pelo nome do .app ou bundle ID)
    func cask(for app: InstalledApp) async -> Cask? {
        try? await ensureLoaded()
        return match(app)
    }

    private func match(_ app: InstalledApp) -> Cask? {
        if let c = byBundleID[app.bundleID] { return c }
        if let c = byAppName[app.fileName.lowercased()], c.matches(app) { return c }
        return nil
    }

    /// Todos os casks indexados por bundle ID (para identificar sobras de apps removidos)
    func cask(forBundleID id: String) async -> Cask? {
        try? await ensureLoaded()
        return byBundleID[id]
    }

    func latest(for app: InstalledApp) async throws -> AvailableVersion? {
        try await ensureLoaded()
        guard let cask = match(app) else {
            return nil
        }
        // Versões do cask podem vir como "1.2.3,4567" (versão,build)
        let parts = cask.version.split(separator: ",", maxSplits: 1).map(String.init)
        // Remove sufixo de commit, ex.: "3.7.2-c8f8c5f2" → "3.7.2"
        let short = (parts.first ?? cask.version)
            .replacingOccurrences(of: #"-[0-9a-f]{7,40}$"#, with: "", options: .regularExpression)

        let shortOrder = VersionComparator.compare(short, app.shortVersion)
        var isNewer = shortOrder == .orderedDescending
        var isOlder = shortOrder == .orderedAscending

        // "versão,build": se o build bate com o instalado, está em dia
        // (ex.: Brave usa 158.1.100.62 no app e 1.100.62.0,200.62 no Homebrew)
        // Só compara builds numéricos (alguns casks usam hashes ou códigos no lugar do build)
        func numeric(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isNumber || $0 == "." } }
        if parts.count > 1, numeric(parts[1]), numeric(app.buildVersion) {
            let buildOrder = VersionComparator.compare(parts[1], app.buildVersion)
            if buildOrder == .orderedSame {
                isNewer = false; isOlder = false
            } else if parts[1].split(separator: ".").count == app.buildVersion.split(separator: ".").count,
                      app.buildVersion != app.shortVersion,
                      short.split(separator: ".").first != app.shortVersion.split(separator: ".").first {
                // Formatos de versão diferentes (Brave: "159.1.101.63" no app, "1.101.66.0" no Homebrew):
                // a versão curta não dá para comparar, então vale o build ("201.63" × "201.66")
                isNewer = buildOrder == .orderedDescending
                isOlder = buildOrder == .orderedAscending
            } else if shortOrder == .orderedSame,
                      // mesmo formato (mesma quantidade de partes) e o build do app não é só a versão repetida
                      parts[1].split(separator: ".").count == app.buildVersion.split(separator: ".").count,
                      app.buildVersion != app.shortVersion {
                isNewer = buildOrder == .orderedDescending
                isOlder = buildOrder == .orderedAscending
            }
        }

        return AvailableVersion(
            version: short,
            source: .homebrew,
            isNewer: isNewer,
            downloadURL: cask.url,
            pageURL: cask.homepage,
            releaseNotesURL: nil,
            caskToken: cask.token,
            sha256: cask.sha256,
            isOlder: isOlder
        )
    }

    func invalidate() {
        loadedAt = nil
    }

    private func ensureLoaded() async throws {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < cacheMaxAge { return }
        if let loadTask { return try await loadTask.value }

        let task = Task { try await self.load() }
        loadTask = task
        defer { loadTask = nil }
        try await task.value
    }

    private func load() async throws {
        let data: Data
        let attrs = try? FileManager.default.attributesOfItem(atPath: cacheFile.path)
        if let modified = attrs?[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < cacheMaxAge,
           let cached = try? Data(contentsOf: cacheFile) {
            data = cached
        } else {
            let (fresh, _) = try await URLSession.shared.data(from: apiURL)
            try? fresh.write(to: cacheFile, options: .atomic)
            data = fresh
        }
        index(data)
        loadedAt = Date()
    }

    /// Nome que o Homebrew usa para a versão atual do macOS
    private static let osCodename: String? = {
        switch ProcessInfo.processInfo.operatingSystemVersion.majorVersion {
        case 13: return "ventura"
        case 14: return "sonoma"
        case 15: return "sequoia"
        case 26: return "tahoe"
        default: return nil
        }
    }()

    /// Variante Intel do cask: a do macOS atual; senão a do macOS mais recente listado
    private static func intelVariation(_ variations: [String: [String: Any]]) -> [String: Any]? {
        if let name = osCodename, let v = variations[name] { return v }
        let order = ["golden_gate", "tahoe", "sequoia", "sonoma", "ventura", "monterey", "big_sur"]
        for name in order { if let v = variations[name] { return v } }
        return nil
    }

    private func index(_ data: Data) {
        guard let casks = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }

        var names: [String: Cask] = [:]
        var bundles: [String: Cask] = [:]
        #if arch(x86_64)
        let isIntel = true
        #else
        let isIntel = false
        #endif

        for raw in casks {
            guard let token = raw["token"] as? String else { continue }
            if (raw["disabled"] as? Bool) == true || (raw["deprecated"] as? Bool) == true { continue }

            var version = raw["version"] as? String ?? ""
            var urlString = raw["url"] as? String
            var sha = raw["sha256"] as? String

            // Em Macs Intel, usa a variante sem "arm64" quando existir
            if isIntel, let variations = raw["variations"] as? [String: [String: Any]],
               let intel = Self.intelVariation(variations) {
                if let v = intel["version"] as? String { version = v }
                if let u = intel["url"] as? String { urlString = u }
                if let s = intel["sha256"] as? String { sha = s }
            }
            guard !version.isEmpty, version != "latest" else { continue }

            // Coleta as instruções de limpeza (zap / uninstall)
            var cleanup: [String] = [], rmdirs: [String] = [], labels: [String] = [], pkgs: [String] = []
            func strings(_ v: Any?) -> [String] {
                if let s = v as? String { return [s] }
                return (v as? [Any])?.compactMap { $0 as? String } ?? []
            }
            for artifact in raw["artifacts"] as? [[String: Any]] ?? [] {
                for key in ["zap", "uninstall"] {
                    for u in artifact[key] as? [[String: Any]] ?? [] {
                        cleanup += strings(u["trash"]) + strings(u["delete"])
                        rmdirs += strings(u["rmdir"])
                        labels += strings(u["launchctl"])
                        pkgs += strings(u["pkgutil"])
                    }
                }
            }

            var ids = Set((labels + pkgs).map { $0.lowercased() })
            for artifact in raw["artifacts"] as? [[String: Any]] ?? [] {
                for u in artifact["uninstall"] as? [[String: Any]] ?? [] {
                    ids.formUnion(strings(u["quit"]).map { $0.lowercased() })
                }
            }
            // Identificadores nos caminhos de limpeza (ex.: ~/Library/Preferences/com.x.App.plist)
            let idPattern = try! NSRegularExpression(pattern: #"(?:^|/)([a-z0-9-]+(?:\.[a-z0-9-]+){2,})(?:\.plist|\.savedstate|/|$)"#,
                                                     options: [.caseInsensitive])
            for path in cleanup {
                let ns = path as NSString
                for m in idPattern.matches(in: path, range: NSRange(location: 0, length: ns.length)) {
                    var id = ns.substring(with: m.range(at: 1)).lowercased()
                    for suffix in [".plist", ".savedstate", ".binarycookies"] where id.hasSuffix(suffix) {
                        id.removeLast(suffix.count)
                    }
                    ids.insert(id)
                }
            }

            let cask = Cask(
                token: token,
                version: version,
                url: urlString.flatMap(URL.init(string:)),
                homepage: (raw["homepage"] as? String).flatMap(URL.init(string:)),
                sha256: (sha == "no_check") ? nil : sha,
                cleanupPaths: cleanup,
                rmdirPaths: rmdirs,
                launchdLabels: labels,
                pkgIDs: pkgs,
                knownIDs: ids
            )
            // Variantes como "firefox@beta" só entram se não houver a principal
            let isVariant = token.contains("@")

            for artifact in raw["artifacts"] as? [[String: Any]] ?? [] {
                if let apps = artifact["app"] as? [Any] {
                    for entry in apps {
                        var name: String?
                        if let s = entry as? String { name = s }
                        if let d = entry as? [String: Any], let t = d["target"] as? String { name = t }
                        guard let name else { continue }
                        let key = (name as NSString).lastPathComponent.lowercased()
                        if !isVariant || names[key] == nil { names[key] = cask }
                    }
                }
                if let uninstall = artifact["uninstall"] as? [[String: Any]] {
                    for u in uninstall {
                        var ids: [String] = []
                        for key in ["quit", "pkgutil"] {
                            if let q = u[key] as? String { ids.append(q) }
                            if let q = u[key] as? [String] { ids += q }
                        }
                        for id in ids where !isVariant || bundles[id] == nil { bundles[id] = cask }
                    }
                }
            }
        }
        byAppName = names
        byBundleID = bundles
    }
}
