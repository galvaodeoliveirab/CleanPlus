import Foundation

/// Varre as pastas de aplicativos e lê o Info.plist de cada .app.
enum AppScanner {
    /// Bundle ID do próprio Atualizador
    static let ownBundleID = "app.atualizador.mac"
    static var searchDirectories: [URL] {
        let fm = FileManager.default
        return [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ]
    }

    static func scan() -> [InstalledApp] {
        let fm = FileManager.default
        var found: [String: InstalledApp] = [:]

        for dir in searchDirectories {
            guard let items = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }

            for item in items where item.pathExtension == "app" {
                if let app = read(appAt: item) {
                    found[app.id] = app
                }
            }
        }

        return found.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func read(appAt url: URL) -> InstalledApp? {
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plistURL) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String
        else { return nil }

        let receipt = url.appendingPathComponent("Contents/_MASReceipt/receipt")
        let isFromAppStore = FileManager.default.fileExists(atPath: receipt.path)

        // Apps da Apple que vêm com o sistema (Safari etc.) são atualizados pelo macOS.
        if bundleID.hasPrefix("com.apple.") && !isFromAppStore { return nil }

        let short = (info["CFBundleShortVersionString"] as? String) ?? ""
        let build = (info["CFBundleVersion"] as? String) ?? ""

        var feed: URL?
        if let s = info["SUFeedURL"] as? String,
           let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            feed = u
        }

        return InstalledApp(
            url: url,
            name: url.deletingPathExtension().lastPathComponent,
            bundleID: bundleID,
            shortVersion: short,
            buildVersion: build,
            sparkleFeedURL: feed,
            isFromAppStore: isFromAppStore,
            sparklePublicKey: info["SUPublicEDKey"] as? String
        )
    }
}
