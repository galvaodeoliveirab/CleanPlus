import AppKit
import Foundation

struct Leftover: Identifiable, Hashable, Sendable {
    enum Confidence: Int, Comparable, Sendable {
        case high, medium, low
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

        var title: String {
            switch self {
            case .high: return "Certeza alta"
            case .medium: return "Provável"
            case .low: return "Revisar (desmarcados por segurança)"
            }
        }
    }

    let url: URL
    var confidence: Confidence
    var reason: String
    var selected: Bool
    /// Título do grupo na tela (confiança, ou o app de origem nas sobras)
    var group: String
    var size: Int64?
    /// Label launchd para desligar o serviço antes de remover
    var launchdLabel: String?
    var isApp = false
    /// Só remove se a pasta estiver vazia (instrução "rmdir" do Homebrew)
    var onlyIfEmpty = false

    var id: String { url.path }
    var isSystem: Bool { !url.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/") }
    var isLaunchd: Bool { launchdLabel != nil }
    /// Pastas de dados de apps que o macOS só deixa mexer com Acesso Total ao Disco
    var isProtectedByMacOS: Bool {
        let p = url.path
        return p.contains("/Library/Containers/") || p.contains("/Library/Group Containers/")
    }
}

struct UninstallPlan: Sendable {
    var title: String
    var app: InstalledApp?
    var items: [Leftover]
    /// Recibos de instalação .pkg a esquecer
    var pkgReceipts: [String]
    /// Processos do app a fechar antes de remover
    var bundleIDs: Set<String>
}

enum LeftoverScanner {
    // MARK: - Desinstalar um app

    static func plan(for app: InstalledApp, installed: [InstalledApp]) async -> UninstallPlan {
        let me = AppIdentity(app)
        let others = installed.filter { $0.id != app.id && $0.bundleID != app.bundleID }.map { AppIdentity($0, deep: false) }
        let sameTeam: [String] = me.teamID.map { team in
            installed.filter { $0.id != app.id && (try? Verifier.teamID(of: $0.url, validate: false)) == team }.map(\.name)
        } ?? []

        // Palavras que identificam ESTE app e não os outros do mesmo desenvolvedor
        // (ex.: "teams" no Microsoft Teams, já que "microsoft" também é do Word)
        let siblingWords = Set(sameTeam.flatMap { words($0) })
        var tokens = Set(words(app.name)).union(me.executable.map { [$0.lowercased()] } ?? [])
        if let last = app.bundleID.split(separator: ".").last, last.count >= 4 { tokens.insert(last.lowercased()) }
        tokens = tokens.filter { $0.count >= 4 && !siblingWords.contains($0) }
        func isSpecific(_ url: URL) -> Bool {
            let p = url.path.lowercased()
            return tokens.contains { p.contains($0) }
        }
        let siblingsNote = "Pode ser usado por outros apps do mesmo desenvolvedor (\(sameTeam.prefix(3).joined(separator: ", ")))"

        var found: [String: Leftover] = [:]
        func add(_ url: URL, _ conf: Leftover.Confidence, _ reason: String,
                 label: String? = nil, isApp: Bool = false, onlyIfEmpty: Bool = false) {
            let url = url.standardizedFileURL
            guard isApp || SearchLocations.isSafeToRemove(url),
                  (try? url.checkResourceIsReachable()) == true || FileManager.default.fileExists(atPath: url.path)
            else { return }
            if let existing = found[url.path], existing.confidence <= conf { return }
            found[url.path] = Leftover(url: url, confidence: conf, reason: reason, selected: conf != .low,
                                       group: conf.title, launchdLabel: label, isApp: isApp, onlyIfEmpty: onlyIfEmpty)
        }

        add(app.url, .high, "O próprio app", isApp: true)

        // Pistas 1 e 2: identificadores e Team ID nos lugares conhecidos
        for loc in SearchLocations.all {
            for entry in entries(of: loc.url) {
                let name = entry.lastPathComponent
                let key = normalize(name)
                switch loc.kind {
                case .byID, .temp:
                    if let id = me.matchingID(key) { add(entry, .high, "Identificador \(id)") }
                case .byName:
                    if me.names.contains(key) { add(entry, .medium, "Pasta com o nome do app") }
                case .groupContainer:
                    let claimedByOther = others.contains { $0.appGroups.contains(key) }
                    if me.appGroups.contains(key) {
                        if claimedByOther {
                            add(entry, .low, "Grupo de dados compartilhado com outro app instalado")
                        } else {
                            add(entry, .high, "Grupo de dados declarado pelo app")
                        }
                    } else if claimedByOther {
                        break
                    } else if let id = me.bundleIDs.first(where: { key.contains($0) }) {
                        add(entry, .high, "Grupo de dados de \(id)")
                    } else if let team = me.teamID?.lowercased(), key.hasPrefix(team + ".") {
                        // grupo do desenvolvedor: se há outros apps dele, só entra se tiver o nome deste app
                        if sameTeam.isEmpty || isSpecific(entry) {
                            add(entry, .medium, "Grupo de dados do mesmo desenvolvedor")
                        }
                    }
                case .launchd:
                    let plist = NSDictionary(contentsOf: entry) as? [String: Any]
                    let label = plist?["Label"] as? String
                    if let id = me.matchingID(key) {
                        add(entry, .high, "Serviço em segundo plano (\(id))", label: label ?? key)
                    } else if let plist, launchdReferences(plist, app: app.url) {
                        add(entry, .high, "Serviço em segundo plano que usa o app", label: label ?? key)
                    }
                case .crashReports:
                    if let exe = me.executable?.lowercased(), !exe.isEmpty,
                       ["_", "-", "."].contains(where: { name.lowercased().hasPrefix(exe + $0) }) {
                        add(entry, .high, "Relatório de falha")
                    }
                }
            }
        }

        // Atalhos de terminal que apontam para dentro do app (ex.: /usr/local/bin/code)
        for dir in ["/usr/local/bin", "/opt/homebrew/bin"] {
            for entry in entries(of: URL(fileURLWithPath: dir)) {
                if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: entry.path),
                   dest.hasPrefix(app.url.path + "/") {
                    add(entry, .high, "Comando de terminal do app")
                }
            }
        }

        // Pista 3: lista de limpeza do Homebrew
        var receipts: Set<String> = []
        if let cask = await HomebrewSource.shared.cask(for: app) {
            let reason = "Lista de limpeza do Homebrew (\(cask.token))"
            for pattern in cask.cleanupPaths {
                for url in expand(pattern) {
                    let shared = !sameTeam.isEmpty && me.matchingID(normalize(url.lastPathComponent)) == nil && !isSpecific(url)
                    add(url, shared ? .low : .high, shared ? siblingsNote : reason)
                }
            }
            for pattern in cask.rmdirPaths {
                for url in expand(pattern) where isEmptyDir(url) { add(url, .high, reason + ", pasta vazia", onlyIfEmpty: true) }
            }
            for label in cask.launchdLabels {
                let shared = !sameTeam.isEmpty && me.matchingID(label.lowercased()) == nil
                    && !tokens.contains { label.lowercased().contains($0) }
                for dir in ["\(SearchLocations.home.path)/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"] {
                    add(URL(fileURLWithPath: "\(dir)/\(label).plist"), shared ? .low : .high, shared ? siblingsNote : reason, label: label)
                }
                add(URL(fileURLWithPath: "/Library/PrivilegedHelperTools/\(label)"), shared ? .low : .high, shared ? siblingsNote : reason)
            }
            receipts.formUnion(cask.pkgIDs.filter(receiptExists))
        }

        // Pista 4: recibos de instalação (.pkg)
        receipts.formUnion(receiptsInstalling(app.url))
        if let all = try? Shell.run("/usr/sbin/pkgutil", ["--pkgs"]) {
            for id in all.split(separator: "\n").map({ String($0).lowercased() }) where me.matchingID(id) != nil {
                receipts.insert(id)
            }
        }
        receipts = receipts.filter { !$0.hasPrefix("com.apple.") }
        for id in receipts {
            for root in packageRoots(id) where !root.path.hasPrefix(app.url.path) {
                let key = normalize(root.lastPathComponent)
                if me.matchingID(key) != nil || me.names.contains(key) || (!tokens.isEmpty && isSpecific(root)) {
                    add(root, .medium, "Instalado pelo pacote \(id)")
                } else {
                    add(root, .low, "Instalado pelo pacote \(id), mas pode conter arquivos de outros apps")
                }
            }
        }

        // Proteção: o que também combina com outro app instalado vai para revisão
        for (path, var item) in found where !item.isApp {
            let key = normalize(item.url.lastPathComponent)
            let mine = me.matchingID(key)?.count ?? 0
            if let other = others.first(where: { o in
                if let theirs = o.matchingID(key) { return theirs.count >= mine }
                return o.names.contains(key)
            }) {
                item.confidence = .low
                item.selected = false
                item.group = Leftover.Confidence.low.title
                item.reason = "Pode pertencer ao app \(other.app.name)"
                found[path] = item
            }
        }

        var items = Array(found.values)
        computeSizes(&items)
        items.sort { ($0.confidence, $0.isApp ? 0 : 1, $0.url.path) < ($1.confidence, $1.isApp ? 0 : 1, $1.url.path) }
        return UninstallPlan(title: app.name, app: app, items: items, pkgReceipts: Array(receipts).sorted(),
                             bundleIDs: Set([app.bundleID]).union(me.bundleIDs))
    }

    // MARK: - Sobras de apps já removidos

    static func orphanPlan() async -> UninstallPlan {
        // Tudo o que está instalado (inclusive apps em subpastas como "Python 3.13")
        let apps = allInstalledApps()
        let identities = apps.map { AppIdentity($0, deep: true) }
        let ids = Set(identities.flatMap(\.bundleIDs))
        let installedGroups = Set(identities.flatMap(\.appGroups))
        let vendors = Set(ids.map(AppIdentity.vendorPrefix))
        let teams = Set(apps.compactMap { (try? Verifier.teamID(of: $0.url, validate: false)) ?? nil }.map { $0.lowercased() })

        // Palavras que ligam um identificador a um app instalado: fornecedor ("jetbrains", "microsoft")
        // e nome do app ("stremio"). Palavras genéricas ficam de fora.
        let generic: Set<String> = ["helper", "update", "updater", "player", "studio", "browser", "manager", "desktop",
                                    "launcher", "service", "agent", "extension", "widget", "share", "shell", "macos",
                                    "setapp", "electron", "github", "local", "company", "group", "groups", "apple", "plus"]
        var linkWords = Set(ids.compactMap { id -> String? in
            let parts = id.split(separator: ".")
            return parts.count >= 2 ? String(parts[1]) : nil
        })
        linkWords.formUnion(apps.flatMap { words($0.name) })
        linkWords = linkWords.filter { $0.count >= 5 && !generic.contains($0) }

        // Casks do Homebrew dos apps instalados (componentes listados neles não são sobras)
        var installedCasks: Set<String> = []
        for app in apps { if let c = await HomebrewSource.shared.cask(for: app) { installedCasks.insert(c.token) } }

        func belongsToInstalled(_ id: String) -> Bool {
            if ids.contains(where: { id == $0 || id.hasPrefix($0 + ".") || $0.hasPrefix(id + ".") }) { return true }
            if vendors.contains(AppIdentity.vendorPrefix(id)) { return true }
            if !linkWords.isDisjoint(with: words(id)) { return true }
            // LaunchServices conhece apps em qualquer lugar do disco
            var parts = id.split(separator: ".")
            while parts.count >= 2 {
                if NSWorkspace.shared.urlForApplication(withBundleIdentifier: parts.joined(separator: ".")) != nil { return true }
                if parts.count <= 3 { break }
                parts.removeLast()
            }
            return false
        }

        let reverseDNS = try! NSRegularExpression(pattern: #"^[a-z][a-z0-9-]*(\.[a-z0-9_-]+){2,}$"#)
        func looksLikeID(_ s: String) -> Bool {
            reverseDNS.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }
        // Apple, Homebrew e bibliotecas usadas dentro de vários apps (não são apps)
        let ignoredPrefixes = ["com.apple.", "apple.", "group.com.apple.", "systemgroup.", "homebrew.", "com.crashlytics",
                               "io.fabric", "org.sparkle-project", "com.plausiblelabs", "net.hockeyapp", "group.is.workflow",
                               "com.hackemist.", "com.onevcat.", "com.firebase.", "com.google.firebase", "org.cocoapods",
                               "io.sentry", "com.mixpanel", "com.segment.", "com.amplitude", "org.swift.", "com.github.sparkle",
                               "org.python.", "org.nodejs.", "com.jetbrains.toolbox", "org.cups.", "io.branch.",
                               "com.microsoft.autoupdate", "com.adobe.acc"]

        var items: [String: Leftover] = [:]
        var orphanDaemonLabels: [String] = []

        for loc in SearchLocations.all where [.byID, .groupContainer, .launchd, .temp].contains(loc.kind) {
            for entry in entries(of: loc.url) {
                // grupo de dados declarado por um app instalado (ex.: group.com.facebook.family do WhatsApp)
                if installedGroups.contains(normalize(entry.lastPathComponent)) { continue }
                var key = normalize(entry.lastPathComponent)
                var team: String?
                // "group.<id>" e "<TEAMID>.<id>" aparecem em várias pastas, não só em Group Containers
                if key.hasPrefix("group.") { key = String(key.dropFirst(6)) }
                if let dot = key.firstIndex(of: "."), key.distance(from: key.startIndex, to: dot) == 10,
                   key[..<dot].contains(where: \.isNumber) {
                    team = String(key[..<dot]); key = String(key[key.index(after: dot)...])
                    if key.hasPrefix("group.") { key = String(key.dropFirst(6)) }
                    if key.hasPrefix("groups.") { key = String(key.dropFirst(7)) }
                }
                guard looksLikeID(key), !ignoredPrefixes.contains(where: { key.hasPrefix($0) || entry.lastPathComponent.lowercased().hasPrefix($0) })
                else { continue }
                if let team, teams.contains(team) { continue }
                if belongsToInstalled(key) { continue }
                var cask = await HomebrewSource.shared.cask(forBundleID: key)
                if cask == nil { cask = await HomebrewSource.shared.cask(forBundleID: entry.deletingPathExtension().lastPathComponent) }
                if let cask, installedCasks.contains(cask.token) { continue }

                var label: String?
                if loc.kind == .launchd {
                    let plist = NSDictionary(contentsOf: entry) as? [String: Any]
                    // serviço cujo programa ainda existe não é sobra
                    if let plist, let program = launchdProgram(plist), FileManager.default.fileExists(atPath: program) { continue }
                    label = (plist?["Label"] as? String) ?? key
                    if loc.system, let label { orphanDaemonLabels.append(label) }
                }

                let groupID = key.split(separator: ".").prefix(3).joined(separator: ".")
                let url = entry.standardizedFileURL
                guard SearchLocations.isSafeToRemove(url) else { continue }
                items[url.path] = Leftover(
                    url: url, confidence: .high,
                    reason: "Nenhum app instalado usa \(key)",
                    selected: !loc.system,
                    group: groupID, launchdLabel: label
                )
            }
        }
        for label in orphanDaemonLabels {
            let helper = URL(fileURLWithPath: "/Library/PrivilegedHelperTools/\(label)")
            if FileManager.default.fileExists(atPath: helper.path) {
                items[helper.path] = Leftover(url: helper, confidence: .high, reason: "Helper do serviço \(label)",
                                              selected: false, group: label.split(separator: ".").prefix(3).joined(separator: "."))
            }
        }

        // Nome amigável do grupo pelo catálogo do Homebrew, quando houver
        var list = Array(items.values)
        var names: [String: String] = [:]
        for g in Set(list.map(\.group)) {
            if let cask = await HomebrewSource.shared.cask(forBundleID: g) { names[g] = "\(cask.token) (\(g))" }
        }
        for i in list.indices { if let n = names[list[i].group] { list[i].group = n } }

        computeSizes(&list)
        list.sort { ($0.group, $0.url.path) < ($1.group, $1.url.path) }
        return UninstallPlan(title: "Sobras de apps removidos", app: nil, items: list, pkgReceipts: [], bundleIDs: [])
    }

    // MARK: - Auxiliares

    static func allInstalledApps() -> [InstalledApp] {
        var apps = AppScanner.scan()
        let fm = FileManager.default
        for dir in AppScanner.searchDirectories {
            for sub in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where sub.pathExtension.isEmpty && sub.lastPathComponent != "Utilities" {
                for item in (try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil)) ?? []
                where item.pathExtension == "app" {
                    if let a = AppScanner.read(appAt: item) { apps.append(a) }
                }
            }
        }
        return apps
    }

    /// Palavras de um nome, em minúsculas
    static func words(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func entries(of dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [])) ?? []
    }

    /// Nome sem extensões típicas, em minúsculas
    static func normalize(_ name: String) -> String {
        var n = name.lowercased()
        for ext in [".plist", ".savedstate", ".binarycookies", ".log", ".app", ".bundle", ".plugin"] where n.hasSuffix(ext) {
            n = String(n.dropLast(ext.count))
        }
        return n
    }

    private static func launchdProgram(_ plist: [String: Any]) -> String? {
        if let p = plist["Program"] as? String { return p }
        if let p = plist["BundleProgram"] as? String { return p }
        return (plist["ProgramArguments"] as? [String])?.first
    }

    private static func launchdReferences(_ plist: [String: Any], app: URL) -> Bool {
        let values = [plist["Program"] as? String, plist["BundleProgram"] as? String] + ((plist["ProgramArguments"] as? [String]) ?? []).map { $0 }
        return values.compactMap { $0 }.contains { $0.hasPrefix(app.path + "/") }
    }

    /// Expande "~" e curingas (*, {a,b}) das listas do Homebrew
    static func expand(_ pattern: String) -> [URL] {
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(pattern, GLOB_TILDE | GLOB_BRACE | GLOB_NOSORT, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { i in
            g.gl_pathv[i].map { URL(fileURLWithPath: String(cString: $0)) }
        }
    }

    private static func isEmptyDir(_ url: URL) -> Bool {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return items.allSatisfy { $0 == ".DS_Store" || $0 == ".localized" }
    }

    private static func receiptExists(_ id: String) -> Bool {
        (try? Shell.run("/usr/sbin/pkgutil", ["--pkg-info", id])) != nil
    }

    private static func receiptsInstalling(_ app: URL) -> [String] {
        guard let out = try? Shell.run("/usr/sbin/pkgutil", ["--file-info", app.path]) else { return [] }
        return out.split(separator: "\n").compactMap { line in
            line.hasPrefix("pkgid: ") ? String(line.dropFirst(7)).lowercased() : nil
        }
    }

    /// Pastas/arquivos "raiz" instalados por um pacote (o primeiro nível abaixo de uma pasta-padrão)
    private static func packageRoots(_ id: String) -> [URL] {
        guard let info = try? Shell.run("/usr/sbin/pkgutil", ["--pkg-info", id]),
              let files = try? Shell.run("/usr/sbin/pkgutil", ["--files", id, "--only-files"])
        else { return [] }
        var volume = "/", location = ""
        for line in info.split(separator: "\n") {
            if line.hasPrefix("volume: ") { volume = String(line.dropFirst(8)) }
            if line.hasPrefix("location: ") { location = String(line.dropFirst(10)) }
        }
        let base = URL(fileURLWithPath: volume).appendingPathComponent(location)
        var standard = Set(SearchLocations.all.map { $0.url.standardizedFileURL.path })
        standard.formUnion(["/Applications", "/usr/local/bin", "/usr/local/lib", "/usr/local/share",
                            "/Library/Frameworks", "/Library/Extensions", "/Library/SystemExtensions"])

        var roots: Set<String> = []
        for rel in files.split(separator: "\n").prefix(50_000) {
            var cur = base.appendingPathComponent(String(rel)).standardizedFileURL
            while cur.path != "/" {
                let parent = cur.deletingLastPathComponent()
                if standard.contains(parent.path) { roots.insert(cur.path); break }
                cur = parent
            }
        }
        return roots.prefix(200).map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func computeSizes(_ items: inout [Leftover]) {
        for i in items.indices { items[i].size = allocatedSize(items[i].url) }
    }

    static func allocatedSize(_ url: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
        if v.isSymbolicLink == true || v.isDirectory != true { return Int64(v.totalFileAllocatedSize ?? 0) }
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [],
                                                     errorHandler: { _, _ in true }) else { return nil }
        var total: Int64 = 0
        for case let f as URL in e {
            total += Int64((try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}

extension AppIdentity {
    /// O bundle ID (deste app) que combina com o nome do item, se houver.
    /// Aceita nomes com prefixo de grupo: "group.<id>" e "<TEAMID>.<id>".
    func matchingID(_ key: String) -> String? {
        var keys = [key]
        if key.hasPrefix("group.") { keys.append(String(key.dropFirst(6))) }
        if let dot = key.firstIndex(of: "."), key.distance(from: key.startIndex, to: dot) == 10 {
            keys.append(String(key[key.index(after: dot)...]))
        }
        return bundleIDs.filter { id in
            keys.contains { k in k == id || k.hasPrefix(id + ".") || k.hasPrefix(id + "_") || k.hasPrefix(id + "-") }
        }.max { $0.count < $1.count }
    }
}
