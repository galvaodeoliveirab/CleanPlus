import Foundation

/// Junta as pistas de como um app se atualiza, para criar uma receita.
enum RecipeHelper {
    static func report(for app: InstalledApp, status: CheckStatus) -> String {
        var lines = [
            "Criar receita para o Atualizador:",
            "App: \(app.name)",
            "Bundle ID: \(app.bundleID)",
            "Versão: \(app.shortVersion) (build \(app.buildVersion))",
            "Caminho: \(app.url.path)",
        ]
        if case .unknown(let reason) = status { lines.append("Situação: \(reason)") }
        if let team = (try? Verifier.teamID(of: app.url, validate: false)) ?? nil {
            lines.append("Team ID: \(team)")
        } else {
            lines.append("Team ID: (sem assinatura de desenvolvedor)")
        }

        let urls = updateURLs(in: app)
        lines.append(urls.isEmpty ? "URLs de atualização no app: nenhuma encontrada"
                                  : "URLs de atualização encontradas no app:\n" + urls.map { "  \($0)" }.joined(separator: "\n"))
        return lines.joined(separator: "\n")
    }

    /// Procura URLs com cara de "verificar atualização" no executável e nos arquivos de configuração
    static func updateURLs(in app: InstalledApp) -> [String] {
        let contents = app.url.appendingPathComponent("Contents")
        var files: [URL] = []
        if let plist = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
           let exe = plist["CFBundleExecutable"] as? String {
            files.append(contents.appendingPathComponent("MacOS/\(exe)"))
        }
        files.append(contents.appendingPathComponent("Resources/app-update.yml"))

        let pattern = #"https?://[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]*(update|release|version|latest|appcast|download)[A-Za-z0-9._~:/?#\[\]@!$&'()*+,;=%-]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }

        var found = Set<String>()
        for file in files {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            // lê até 150 MB em blocos
            var read = 0
            while read < 150_000_000, let chunk = try? handle.read(upToCount: 8_000_000), !chunk.isEmpty {
                read += chunk.count
                // separa URLs que estão grudadas umas nas outras no binário
                let text = String(decoding: chunk.map { (32...126).contains($0) ? $0 : 10 }, as: UTF8.self)
                    .replacingOccurrences(of: "https://", with: "\nhttps://")
                    .replacingOccurrences(of: "http://", with: "\nhttp://")
                for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    if let r = Range(m.range, in: text) { found.insert(String(text[r])) }
                }
            }
        }
        return found.filter { $0.count < 200 }.sorted().prefix(25).map { $0 }
    }
}
