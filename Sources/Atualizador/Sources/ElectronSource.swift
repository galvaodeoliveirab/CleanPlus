import Foundation

/// Apps Electron que usam o `electron-updater` trazem um `app-update.yml`
/// dizendo onde publicam o manifesto `latest-mac.yml` (versão, arquivos e SHA-512).
enum ElectronSource {
    static func hasConfig(_ app: InstalledApp) -> Bool {
        FileManager.default.fileExists(atPath: configURL(app).path)
    }

    private static func configURL(_ app: InstalledApp) -> URL {
        app.url.appendingPathComponent("Contents/Resources/app-update.yml")
    }

    static func latest(for app: InstalledApp) async throws -> AvailableVersion? {
        guard let text = try? String(contentsOf: configURL(app), encoding: .utf8) else { return nil }
        let config = SimpleYAML.topLevel(text)
        let channel = config["channel"] ?? "latest"

        let base: URL
        switch config["provider"] {
        case "github":
            guard let owner = config["owner"], let repo = config["repo"] else { return nil }
            base = URL(string: "https://github.com/\(owner)/\(repo)/releases/latest/download/")!
        case "generic":
            guard var s = config["url"] else { return nil }
            if !s.hasSuffix("/") { s += "/" }
            guard let u = URL(string: s) else { return nil }
            base = u
        default:
            return nil
        }

        let manifestURL = base.appendingPathComponent("\(channel)-mac.yml")
        let (data, response) = try await URLSession.shared.data(from: manifestURL)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        let manifest = String(decoding: data, as: UTF8.self)

        let top = SimpleYAML.topLevel(manifest)
        guard let version = top["version"] else { return nil }
        let files = SimpleYAML.listOfMaps(manifest, key: "files")

        // Escolhe o arquivo da arquitetura do Mac (prefere .zip, como o próprio electron-updater)
        #if arch(arm64)
        let mine = ["arm64", "universal"], other = ["x64", "x86_64", "intel"]
        #else
        let mine = ["x64", "x86_64", "intel", "universal"], other = ["arm64"]
        #endif
        func score(_ f: [String: String]) -> Int {
            let name = (f["url"] ?? "").lowercased()
            var s = 0
            if mine.contains(where: name.contains) { s += 10 }
            if other.contains(where: name.contains) { s -= 100 }
            if name.hasSuffix(".zip") { s += 2 } else if name.hasSuffix(".dmg") { s += 1 } else { s -= 50 }
            return s
        }
        let file = files.max { score($0) < score($1) }
        guard let file, score(file) > -50, let rel = file["url"] else { return nil }

        let order = VersionComparator.compare(version, app.shortVersion)
        return AvailableVersion(
            version: version,
            source: .electron,
            isNewer: order == .orderedDescending,
            downloadURL: URL(string: rel, relativeTo: base)?.absoluteURL,
            sha512: file["sha512"],
            isOlder: order == .orderedAscending
        )
    }
}

/// Leitor mínimo de YAML, suficiente para os arquivos do electron-updater.
enum SimpleYAML {
    private static func clean(_ s: Substring) -> String {
        var v = s.trimmingCharacters(in: .whitespaces)
        if v.count >= 2, let f = v.first, f == v.last, f == "\"" || f == "'" { v = String(v.dropFirst().dropLast()) }
        return v
    }

    /// Pares "chave: valor" sem indentação
    static func topLevel(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix(" ") && !line.hasPrefix("-") {
            guard let i = line.firstIndex(of: ":") else { continue }
            let value = clean(line[line.index(after: i)...])
            if !value.isEmpty { out[String(line[..<i]).trimmingCharacters(in: .whitespaces)] = value }
        }
        return out
    }

    /// Lista de mapas sob uma chave, ex.: files: [ {url, sha512, size} ]
    static func listOfMaps(_ text: String, key: String) -> [[String: String]] {
        var result: [[String: String]] = []
        var inside = false
        var current: [String: String]?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if !line.hasPrefix(" ") && !line.hasPrefix("-") {
                if inside { break }
                inside = line.hasPrefix("\(key):")
                continue
            }
            guard inside else { continue }
            var body = line.trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("- ") {
                if let c = current { result.append(c) }
                current = [:]
                body = String(body.dropFirst(2))
            }
            if let i = body.firstIndex(of: ":") {
                current?[String(body[..<i])] = clean(body[body.index(after: i)...])
            }
        }
        if let c = current { result.append(c) }
        return result
    }
}
