import AppKit
import Foundation

/// Um serviço que o macOS abre sozinho (LaunchAgent / LaunchDaemon).
struct StartupItem: Identifiable, Sendable {
    enum Scope: String, Sendable {
        case user = "Só para você"
        case allUsers = "Todos os usuários"
        case system = "Serviço do sistema"
    }

    var id: String { plist.path }
    let plist: URL
    let label: String
    let program: String?
    let scope: Scope
    let runAtLoad: Bool
    let keepAlive: Bool
    let isLoaded: Bool
    /// App dono do serviço, quando dá para descobrir
    let ownerApp: URL?

    /// O programa que ele abre não existe mais (sobra de app removido)
    var isBroken: Bool {
        guard let program, program.hasPrefix("/") else { return false }
        return !FileManager.default.fileExists(atPath: program)
    }

    var ownerName: String {
        if let ownerApp { return FileManager.default.displayName(atPath: ownerApp.path).replacingOccurrences(of: ".app", with: "") }
        let friendly = JunkScanner.friendlyName(for: label)
        guard friendly == label else { return friendly }
        // "com.google.keystone.agent" → "Google · keystone agent"
        let parts = label.split(separator: ".").map(String.init)
        guard parts.count >= 3, ["com", "org", "net", "io", "app", "local"].contains(parts[0]) else { return label }
        let vendor = parts[1].prefix(1).uppercased() + parts[1].dropFirst()
        return "\(vendor) · \(parts.dropFirst(2).joined(separator: " "))"
    }

    var needsAdmin: Bool { scope != .user }
}

enum StartupScanner {
    static func scan() -> [StartupItem] {
        let home = SearchLocations.home
        let folders: [(URL, StartupItem.Scope)] = [
            (home.appendingPathComponent("Library/LaunchAgents"), .user),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), .allUsers),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), .system),
        ]
        let loaded = loadedLabels()
        var items: [StartupItem] = []
        for (folder, scope) in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "plist" {
                guard let dict = NSDictionary(contentsOf: file) as? [String: Any] else { continue }
                let label = dict["Label"] as? String ?? file.deletingPathExtension().lastPathComponent
                let program = dict["Program"] as? String ?? (dict["ProgramArguments"] as? [String])?.first
                let keepAlive: Bool = (dict["KeepAlive"] as? Bool) ?? (dict["KeepAlive"] is [String: Any])
                items.append(StartupItem(
                    plist: file, label: label, program: program, scope: scope,
                    runAtLoad: dict["RunAtLoad"] as? Bool ?? false, keepAlive: keepAlive,
                    isLoaded: loaded.contains(label), ownerApp: owner(of: program)))
            }
        }
        return items.sorted { $0.ownerName.localizedCaseInsensitiveCompare($1.ownerName) == .orderedAscending }
    }

    /// Serviços carregados na sessão do usuário (os do sistema não aparecem sem senha)
    private static func loadedLabels() -> Set<String> {
        guard let out = try? Shell.run("/bin/launchctl", ["list"]) else { return [] }
        return Set(out.split(separator: "\n").dropFirst().compactMap { line in
            line.split(separator: "\t").last.map(String.init)
        })
    }

    /// "/Applications/Foo.app/Contents/…" → /Applications/Foo.app
    private static func owner(of program: String?) -> URL? {
        guard let program, let r = program.range(of: ".app/") else { return nil }
        let app = String(program[..<r.lowerBound]) + ".app"
        return FileManager.default.fileExists(atPath: app) ? URL(fileURLWithPath: app) : nil
    }

    /// Desliga o serviço e manda o arquivo dele para o Lixo
    static func remove(_ item: StartupItem) async throws {
        let uid = getuid()
        if item.scope == .user {
            _ = try? Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(item.label)"])
            try FileManager.default.trashItem(at: item.plist, resultingItemURL: nil)
            return
        }
        let q = AdminRunner.quote
        let domain = item.scope == .system ? "system" : "gui/\(uid)"
        let dest = SystemStats.trashURL.appendingPathComponent("\(item.plist.lastPathComponent) \(UUID().uuidString.prefix(6))").path
        try await AdminRunner.run("""
            ( /bin/launchctl bootout \(domain)/\(q(item.label)) >/dev/null 2>&1 ) || true; \
            /bin/mv \(q(item.plist.path)) \(q(dest)) && /usr/sbin/chown \(uid) \(q(dest))
            """)
    }

    static func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
