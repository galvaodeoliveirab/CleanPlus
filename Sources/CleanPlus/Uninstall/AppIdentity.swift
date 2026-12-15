import Foundation
import Security

/// Tudo o que identifica um app no disco: os bundle IDs dele e de todos os
/// componentes internos (helpers, extensões, widgets), nomes e desenvolvedor.
struct AppIdentity: Sendable {
    let app: InstalledApp
    /// bundle ID principal + IDs de helpers/extensões (minúsculos)
    let bundleIDs: Set<String>
    /// Nomes possíveis do app (minúsculos): nome do arquivo, CFBundleName, executável
    let names: Set<String>
    /// Nome do executável principal (para relatórios de falha)
    let executable: String?
    /// Team ID do desenvolvedor
    let teamID: String?
    /// Grupos de dados que o app declara na assinatura (com.apple.security.application-groups)
    let appGroups: Set<String>

    init(_ app: InstalledApp, deep: Bool = true) {
        self.app = app
        let contents = app.url.appendingPathComponent("Contents")
        let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) as? [String: Any] ?? [:]

        var ids: Set<String> = [app.bundleID.lowercased()]
        if deep { ids.formUnion(Self.nestedBundleIDs(in: contents)) }
        bundleIDs = ids

        var names: Set<String> = [app.name.lowercased()]
        for key in ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"] {
            if let n = info[key] as? String { names.insert(n.lowercased()) }
        }
        // nomes muito curtos ou genéricos geram falsos positivos
        let generic: Set<String> = ["app", "electron", "helper", "launcher", "main", "run", "start", "update", "updater"]
        self.names = names.filter { $0.count >= 3 && !generic.contains($0) }
        executable = info["CFBundleExecutable"] as? String
        teamID = deep ? ((try? Verifier.teamID(of: app.url, validate: false)) ?? nil) : nil
        appGroups = Self.appGroups(of: app.url)
    }

    /// Lê os "application groups" dos entitlements da assinatura
    static func appGroups(of url: URL) -> Set<String> {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return [] }
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSRequirementInformation), &info)
        let ent = (info as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        let groups = ent?["com.apple.security.application-groups"] as? [String] ?? []
        return Set(groups.map { $0.lowercased() })
    }

    /// IDs de .app/.appex/.xpc internos e dos helpers em Library/LaunchServices.
    /// Frameworks ficam de fora (ex.: Sparkle é usado por muitos apps).
    private static func nestedBundleIDs(in contents: URL) -> Set<String> {
        var ids: Set<String> = []
        let fm = FileManager.default
        guard let e = fm.enumerator(at: contents, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return ids }
        for case let url as URL in e {
            let ext = url.pathExtension.lowercased()
            // pastas enormes sem helpers (ex.: Xcode/Contents/Developer)
            if e.level > 5 || ext == "framework"
                || (e.level == 1 && ["Resources", "Developer", "_CodeSignature", "_MASReceipt"].contains(url.lastPathComponent)) {
                e.skipDescendants(); continue
            }
            if ["app", "appex", "xpc"].contains(ext) {
                let plist = url.appendingPathComponent("Contents/Info.plist")
                if let id = (NSDictionary(contentsOf: plist)?["CFBundleIdentifier"] as? String) {
                    ids.insert(id.lowercased())
                }
            }
            // Helpers privilegiados: o arquivo se chama pelo bundle ID
            if url.deletingLastPathComponent().lastPathComponent == "LaunchServices",
               url.lastPathComponent.split(separator: ".").count >= 3 {
                ids.insert(url.lastPathComponent.lowercased())
            }
        }
        return ids
    }

    /// Prefixo do fornecedor, ex.: "com.google" de "com.google.Chrome"
    static func vendorPrefix(_ id: String) -> String {
        id.lowercased().split(separator: ".").prefix(2).joined(separator: ".")
    }
}

/// Lugares onde apps deixam arquivos.
enum SearchLocations {
    enum Kind: Sendable { case byID, byName, groupContainer, launchd, crashReports, temp }

    struct Location: Sendable {
        let url: URL
        let kind: Kind
        /// Arquivos de dados do usuário (merecem mais cuidado)
        let holdsUserData: Bool
        let system: Bool
    }

    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    static var all: [Location] {
        let lib = home.appendingPathComponent("Library")
        func u(_ p: String, _ k: Kind, data: Bool = false) -> Location {
            Location(url: lib.appendingPathComponent(p), kind: k, holdsUserData: data, system: false)
        }
        func s(_ p: String, _ k: Kind, data: Bool = false) -> Location {
            Location(url: URL(fileURLWithPath: "/Library").appendingPathComponent(p), kind: k, holdsUserData: data, system: true)
        }
        var list: [Location] = [
            u("Application Support", .byName, data: true),
            u("Application Support", .byID, data: true),
            u("Application Support/CrashReporter", .crashReports),
            u("Application Scripts", .byID),
            u("Caches", .byID), u("Caches", .byName),
            u("Containers", .byID, data: true),
            u("Group Containers", .groupContainer, data: true),
            u("Preferences", .byID, data: true),
            u("Preferences/ByHost", .byID, data: true),
            u("Saved Application State", .byID),
            u("HTTPStorages", .byID),
            u("WebKit", .byID),
            u("Cookies", .byID),
            u("Logs", .byID), u("Logs", .byName),
            u("Logs/DiagnosticReports", .crashReports),
            u("LaunchAgents", .launchd),
            u("Internet Plug-Ins", .byName),
            u("Services", .byName),
            u("QuickLook", .byName),
            u("Autosave Information", .byID),
            s("Application Support", .byName), s("Application Support", .byID),
            s("Caches", .byID),
            s("Preferences", .byID),
            s("Logs", .byID), s("Logs", .byName),
            s("LaunchAgents", .launchd),
            s("LaunchDaemons", .launchd),
            s("PrivilegedHelperTools", .byID),
            s("Internet Plug-Ins", .byName),
            s("Audio/Plug-Ins/HAL", .byName),
            s("Audio/Plug-Ins/Components", .byName),
            s("Screen Savers", .byName),
            s("PreferencePanes", .byName),
            s("Input Methods", .byName),
        ]
        // Pastas temporárias do usuário (/var/folders/…/C e …/T)
        for name in [_CS_DARWIN_USER_CACHE_DIR, _CS_DARWIN_USER_TEMP_DIR] {
            var buf = [CChar](repeating: 0, count: 1024)
            if confstr(name, &buf, buf.count) > 0 {
                list.append(Location(url: URL(fileURLWithPath: String(cString: buf)), kind: .temp,
                                     holdsUserData: false, system: false))
            }
        }
        return list
    }

    /// Pastas-base que nunca podem ser removidas inteiras
    static var protectedRoots: Set<String> {
        var set = Set(all.map { $0.url.standardizedFileURL.path })
        for p in ["/", "/Applications", "/Library", "/System", "/Users", "/usr", "/usr/local", "/usr/local/bin",
                  "/private", "/private/var", "/opt", "/bin", "/sbin", "/etc", "/var",
                  home.path, home.appendingPathComponent("Library").path,
                  home.appendingPathComponent("Documents").path, home.appendingPathComponent("Desktop").path,
                  home.appendingPathComponent("Downloads").path, home.appendingPathComponent("Applications").path] {
            set.insert(URL(fileURLWithPath: p).standardizedFileURL.path)
        }
        return set
    }

    /// Só remove o que está DENTRO de uma pasta-base, nunca a própria pasta-base nem o sistema
    static func isSafeToRemove(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if protectedRoots.contains(path) { return false }
        if path.hasPrefix("/System/") || path.hasPrefix("/usr/bin") || path.hasPrefix("/usr/sbin")
            || path.hasPrefix("/usr/lib") || path.hasPrefix("/bin/") || path.hasPrefix("/sbin/") { return false }
        // apps da Apple
        if path.hasPrefix("/Applications/") && url.pathExtension == "app",
           let id = Bundle(url: url)?.bundleIdentifier, id.hasPrefix("com.apple.") { return false }
        return path.split(separator: "/").count >= 2
    }
}
