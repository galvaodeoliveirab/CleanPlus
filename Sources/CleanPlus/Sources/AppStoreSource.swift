import Foundation

/// Consulta a versão publicada na Mac App Store pela API pública de lookup.
///
/// Atenção: apps "universais" (mesmo app para iPhone/iPad e Mac, como Kindle e WhatsApp)
/// aparecem só com o registro do iPhone (`kind: software`). A versão ali é a do iOS
/// e não serve para saber se há atualização no Mac.
enum AppStoreSource {
    enum Result {
        case version(AvailableVersion)
        /// Só existe o registro do iPhone/iPad (app universal). A versão desse registro
        /// costuma ser a mesma do app de Mac, então serve de referência.
        case universalApp(pageURL: URL?, version: String?)
    }

    static func latest(for app: InstalledApp) async throws -> Result? {
        let country = Locale.current.region?.identifier.lowercased() ?? "us"
        var universal: (page: URL?, version: String?)?

        for c in Array(Set([country, "us"])) {
            guard let result = try await lookup(bundleID: app.bundleID, country: c) else { continue }
            let page = (result["trackViewUrl"] as? String)
                .flatMap { URL(string: $0.replacingOccurrences(of: "https://", with: "macappstore://")) }

            guard result["kind"] as? String == "mac-software" else {
                let v = (result["version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                if universal == nil || universal?.version == nil { universal = (page, v) }
                continue
            }
            let version = result["version"] as? String ?? ""
            guard !version.isEmpty else { continue }

            // Versão que exige um macOS mais novo que o deste Mac não conta como atualização
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let osString = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            let minOS = result["minimumOsVersion"] as? String ?? "0"
            let installable = VersionComparator.compare(minOS, osString) != .orderedDescending

            let order = VersionComparator.compare(version, app.shortVersion)
            return .version(AvailableVersion(
                version: version,
                source: .appStore,
                isNewer: installable && order == .orderedDescending,
                downloadURL: nil,
                pageURL: page,
                releaseNotesURL: nil,
                isOlder: order == .orderedAscending
            ))
        }
        if let universal { return .universalApp(pageURL: universal.page, version: universal.version) }
        return nil
    }

    private static func lookup(bundleID: String, country: String) async throws -> [String: Any]? {
        var comps = URLComponents(string: "https://itunes.apple.com/lookup")!
        comps.queryItems = [
            .init(name: "bundleId", value: bundleID),
            .init(name: "country", value: country),
            .init(name: "entity", value: "macSoftware"),
        ]
        let (data, _) = try await URLSession.shared.data(from: comps.url!)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["results"] as? [[String: Any]])?.first
    }
}
