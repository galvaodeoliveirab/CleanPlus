import AppKit
import Foundation

/// Um item que a limpeza pode mandar para o Lixo.
struct JunkItem: Identifiable, Sendable {
    var id: String { url.path }
    let url: URL
    var name: String
    var detail: String
    var size: Int64
    var selected: Bool
}

/// Um grupo da limpeza (caches de apps, logs, navegadores…)
struct JunkCategory: Identifiable, Sendable {
    enum Kind: String, Sendable, CaseIterable {
        case appCaches, logs, browsers, developer, installers
    }
    var id: Kind { kind }
    let kind: Kind
    var items: [JunkItem]

    var title: String {
        switch kind {
        case .appCaches: return "Caches de apps"
        case .logs: return "Logs e relatórios de falha"
        case .browsers: return "Caches dos navegadores"
        case .developer: return "Arquivos de desenvolvimento"
        case .installers: return "Instaladores baixados"
        }
    }

    var icon: String {
        switch kind {
        case .appCaches: return "shippingbox"
        case .logs: return "doc.text.magnifyingglass"
        case .browsers: return "globe"
        case .developer: return "hammer"
        case .installers: return "arrow.down.doc"
        }
    }

    var explanation: String {
        switch kind {
        case .appCaches: return "Arquivos temporários que os apps recriam sozinhos. Os de apps abertos ficam desmarcados."
        case .logs: return "Registros antigos de apps e relatórios de travamento. Não afetam nada se forem removidos."
        case .browsers: return "Páginas e imagens guardadas pelos navegadores. Logins, senhas e histórico não são tocados."
        case .developer: return "DerivedData do Xcode, simuladores, caches do Gradle, npm e similares. São recriados no próximo build."
        case .installers: return ".dmg e .pkg na pasta Downloads. Ficam desmarcados: confira antes."
        }
    }

    var selectedBytes: Int64 { items.filter(\.selected).map(\.size).reduce(0, +) }
    var totalBytes: Int64 { items.map(\.size).reduce(0, +) }
}

/// Procura arquivos descartáveis. Só lê: quem remove é o `JunkCleaner`.
enum JunkScanner {
    private static var home: URL { SearchLocations.home }
    private static var library: URL { home.appendingPathComponent("Library") }

    /// Pastas de cache dos navegadores (ficam fora de "Caches de apps" para não contar duas vezes)
    private static let browserCaches: [(name: String, path: String)] = [
        ("Safari", "Library/Caches/com.apple.Safari"),
        ("Google Chrome", "Library/Caches/Google/Chrome"),
        ("Brave", "Library/Caches/BraveSoftware/Brave-Browser"),
        ("Microsoft Edge", "Library/Caches/Microsoft Edge"),
        ("Arc", "Library/Caches/company.thebrowser.Browser"),
        ("Firefox", "Library/Caches/Firefox"),
        ("Opera", "Library/Caches/com.operasoftware.Opera"),
        ("Vivaldi", "Library/Caches/com.vivaldi.Vivaldi"),
    ]

    /// Itens de ~/Library/Caches que não devem ser mexidos
    private static let protectedCacheNames: Set<String> = [
        "com.apple.HomeKit", "com.apple.Safari", "CloudKit", "com.apple.containermanagerd",
        "com.apple.ap.adprivacyd", "FamilyCircle", "com.apple.findmy.fmipcore", "com.apple.iCloudHelper",
        "Google", "BraveSoftware", "Microsoft Edge", "company.thebrowser.Browser", "Firefox",
        "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
    ]

    private static let developerPaths: [(name: String, path: String, selected: Bool)] = [
        ("Xcode · DerivedData", "Library/Developer/Xcode/DerivedData", true),
        ("Xcode · iOS DeviceSupport", "Library/Developer/Xcode/iOS DeviceSupport", true),
        ("Xcode · watchOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport", true),
        ("Xcode · Archives", "Library/Developer/Xcode/Archives", false),
        ("Simuladores · caches", "Library/Developer/CoreSimulator/Caches", true),
        ("Gradle · caches", ".gradle/caches", true),
        ("Gradle · daemons", ".gradle/daemon", true),
        ("Android · cache", ".android/cache", true),
        ("npm · cache", ".npm/_cacache", true),
        ("Yarn · cache", "Library/Caches/Yarn", true),
        ("pnpm · store", "Library/pnpm/store", true),
        ("CocoaPods · cache", "Library/Caches/CocoaPods", true),
        ("Swift Package Manager · cache", "Library/Caches/org.swift.swiftpm", true),
        ("Homebrew · downloads", "Library/Caches/Homebrew", true),
        ("pip · cache", "Library/Caches/pip", true),
    ]

    static func scan() async -> [JunkCategory] {
        let running = await MainActor.run { runningBundleIDs() }
        async let caches = appCaches(running: running)
        async let logs = self.logs()
        async let browsers = self.browsers(running: running)
        async let dev = developer()
        async let installers = self.installers()
        return await [caches, logs, browsers, dev, installers]
            .filter { !$0.items.isEmpty }
    }

    @MainActor private static func runningBundleIDs() -> Set<String> {
        // identificadores e nomes: alguns apps usam o próprio nome como pasta de cache
        Set(NSWorkspace.shared.runningApplications.flatMap {
            [$0.bundleIdentifier?.lowercased(), $0.localizedName?.lowercased()].compactMap { $0 }
        })
    }

    // MARK: Categorias

    private static func appCaches(running: Set<String>) -> JunkCategory {
        let root = library.appendingPathComponent("Caches")
        let developerRoots = Set(developerPaths.map { home.appendingPathComponent($0.path).path })
        var items: [JunkItem] = []
        for url in children(of: root) {
            let name = url.lastPathComponent
            if protectedCacheNames.contains(name) || developerRoots.contains(url.path) { continue }
            if name == Bundle.main.bundleIdentifier { continue }
            guard let size = LeftoverScanner.allocatedSize(url), size > 0 else { continue }
            let isRunning = running.contains(name.lowercased())
            items.append(JunkItem(url: url, name: friendlyName(for: name), detail: isRunning ? "app aberto" : name,
                                  size: size, selected: !isRunning))
        }
        return JunkCategory(kind: .appCaches, items: items.sorted { $0.size > $1.size })
    }

    private static func logs() -> JunkCategory {
        var items: [JunkItem] = []
        for url in children(of: library.appendingPathComponent("Logs")) {
            guard let size = LeftoverScanner.allocatedSize(url), size > 0 else { continue }
            let name = url.lastPathComponent
            items.append(JunkItem(url: url, name: name == "DiagnosticReports" ? "Relatórios de falha" : friendlyName(for: name),
                                  detail: "~/Library/Logs/\(name)", size: size, selected: true))
        }
        return JunkCategory(kind: .logs, items: items.sorted { $0.size > $1.size })
    }

    private static func browsers(running: Set<String>) -> JunkCategory {
        let ids = ["Safari": "com.apple.safari", "Google Chrome": "com.google.chrome",
                   "Brave": "com.brave.browser", "Microsoft Edge": "com.microsoft.edgemac",
                   "Arc": "company.thebrowser.browser", "Firefox": "org.mozilla.firefox",
                   "Opera": "com.operasoftware.opera", "Vivaldi": "com.vivaldi.vivaldi"]
        var items: [JunkItem] = []
        for b in browserCaches {
            let url = home.appendingPathComponent(b.path)
            guard let size = LeftoverScanner.allocatedSize(url), size > 0 else { continue }
            let isRunning = ids[b.name].map(running.contains) ?? false
            items.append(JunkItem(url: url, name: b.name, detail: isRunning ? "navegador aberto: feche antes" : "cache",
                                  size: size, selected: !isRunning))
        }
        return JunkCategory(kind: .browsers, items: items.sorted { $0.size > $1.size })
    }

    private static func developer() -> JunkCategory {
        var items: [JunkItem] = []
        for d in developerPaths {
            let url = home.appendingPathComponent(d.path)
            guard let size = LeftoverScanner.allocatedSize(url), size > 0 else { continue }
            items.append(JunkItem(url: url, name: d.name, detail: url.path.abbreviatingHome, size: size, selected: d.selected))
        }
        return JunkCategory(kind: .developer, items: items.sorted { $0.size > $1.size })
    }

    private static func installers() -> JunkCategory {
        let downloads = home.appendingPathComponent("Downloads")
        let exts: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]
        var items: [JunkItem] = []
        let fmt = RelativeDateTimeFormatter()
        fmt.locale = Locale(identifier: "pt_BR")
        guard let e = FileManager.default.enumerator(at: downloads, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            return JunkCategory(kind: .installers, items: [])
        }
        for case let url as URL in e where exts.contains(url.pathExtension.lowercased()) {
            guard let size = LeftoverScanner.allocatedSize(url), size > 0 else { continue }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let age = date.map { "baixado \(fmt.localizedString(for: $0, relativeTo: Date()))" } ?? ""
            items.append(JunkItem(url: url, name: url.lastPathComponent, detail: age, size: size, selected: false))
        }
        return JunkCategory(kind: .installers, items: items.sorted { $0.size > $1.size })
    }

    // MARK: Ajudantes

    private static func children(of url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles])) ?? []
    }

    /// "com.spotify.client" → "Spotify", quando o app está instalado; senão o próprio nome.
    static func friendlyName(for key: String) -> String {
        if key.contains("."),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return key
    }
}

/// Manda os itens escolhidos para o Lixo.
enum JunkCleaner {
    struct Result: Sendable {
        var movedCount = 0
        var movedBytes: Int64 = 0
        var failures: [(path: String, reason: String)] = []
    }

    static func clean(_ items: [JunkItem]) -> Result {
        let fm = FileManager.default
        var r = Result()
        for item in items {
            do {
                try fm.trashItem(at: item.url, resultingItemURL: nil)
                r.movedCount += 1
                r.movedBytes += item.size
            } catch {
                let reason = item.url.path.contains("com.apple.Safari") && !FullDiskAccess.isGranted
                    ? "Protegido pelo macOS: libere o Acesso Total ao Disco"
                    : "Sem permissão ou em uso"
                r.failures.append((item.url.path, reason))
            }
        }
        return r
    }
}
