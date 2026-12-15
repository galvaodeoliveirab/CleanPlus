import Foundation

/// Lê o "appcast" (feed XML) do Sparkle, usado pela maioria dos apps distribuídos fora da App Store.
enum SparkleSource {
    struct Item {
        var title: String?
        var version: String?           // sparkle:version (build, compara com CFBundleVersion)
        var shortVersion: String?      // sparkle:shortVersionString
        var minimumSystemVersion: String?
        var channel: String?
        var os: String?
        var downloadURL: URL?
        var edSignature: String?
        var releaseNotesURL: URL?
        var link: URL?
    }

    static func latest(for app: InstalledApp, feed: URL) async throws -> AvailableVersion? {
        var request = URLRequest(url: feed, timeoutInterval: 20)
        request.setValue("Atualizador/0.1 Sparkle/2", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }

        let items = AppcastParser.parse(data)
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        let osString = "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"

        let candidates = items.filter { item in
            guard item.version != nil || item.shortVersion != nil else { return false }
            if item.channel != nil { return false } // canais beta etc.
            if let os = item.os, !os.lowercased().contains("mac") { return false }
            if let min = item.minimumSystemVersion,
               VersionComparator.compare(min, osString) == .orderedDescending { return false }
            return true
        }

        // O mais recente pelo número de build (como o Sparkle faz), senão pela versão curta
        let best = candidates.max { a, b in
            let va = a.version ?? a.shortVersion ?? ""
            let vb = b.version ?? b.shortVersion ?? ""
            return VersionComparator.compare(va, vb) == .orderedAscending
        }
        guard let best else { return nil }

        let order: ComparisonResult
        if let build = best.version, !app.buildVersion.isEmpty {
            order = VersionComparator.compare(build, app.buildVersion)
        } else {
            order = VersionComparator.compare(best.shortVersion ?? best.version ?? "", app.shortVersion)
        }
        let isNewer = order == .orderedDescending

        return AvailableVersion(
            version: best.shortVersion ?? best.version ?? "?",
            source: .sparkle,
            isNewer: isNewer,
            downloadURL: best.downloadURL,
            pageURL: best.link,
            releaseNotesURL: best.releaseNotesURL,
            edSignature: best.edSignature,
            isOlder: order == .orderedAscending
        )
    }
}

private final class AppcastParser: NSObject, XMLParserDelegate {
    private var items: [SparkleSource.Item] = []
    private var current: SparkleSource.Item?
    private var text = ""
    private var deltasDepth = 0

    static func parse(_ data: Data) -> [SparkleSource.Item] {
        let delegate = AppcastParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.items
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attrs: [String: String] = [:]) {
        text = ""
        switch name {
        case "item":
            current = SparkleSource.Item()
        case "sparkle:deltas":
            deltasDepth += 1
        case "enclosure" where current != nil && deltasDepth == 0:
            if let u = attrs["url"] { current?.downloadURL = URL(string: u) }
            if let v = attrs["sparkle:version"] { current?.version = v }
            if let v = attrs["sparkle:shortVersionString"] { current?.shortVersion = v }
            if let v = attrs["sparkle:os"] { current?.os = v }
            if let v = attrs["sparkle:edSignature"] { current?.edSignature = v }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { text = "" }

        if name == "sparkle:deltas" { deltasDepth = max(0, deltasDepth - 1); return }
        if name == "item" {
            if let c = current { items.append(c) }
            current = nil
            return
        }
        guard current != nil, deltasDepth == 0, !value.isEmpty else { return }

        switch name {
        case "title": current?.title = value
        case "sparkle:version": current?.version = value
        case "sparkle:shortVersionString": current?.shortVersion = value
        case "sparkle:minimumSystemVersion": current?.minimumSystemVersion = value
        case "sparkle:channel": current?.channel = value
        case "sparkle:releaseNotesLink", "sparkle:fullReleaseNotesLink":
            if current?.releaseNotesURL == nil { current?.releaseNotesURL = URL(string: value) }
        case "link": current?.link = URL(string: value)
        default: break
        }
    }
}
