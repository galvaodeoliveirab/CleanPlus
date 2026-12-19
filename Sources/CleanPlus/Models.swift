import Foundation

/// Um app encontrado no disco.
struct InstalledApp: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let bundleID: String
    /// CFBundleShortVersionString (versão "de marketing", ex.: 2.4.1)
    let shortVersion: String
    /// CFBundleVersion (número de build)
    let buildVersion: String
    /// SUFeedURL do Sparkle, se o app usar Sparkle
    let sparkleFeedURL: URL?
    /// Tem recibo da Mac App Store
    let isFromAppStore: Bool
    /// SUPublicEDKey: chave pública EdDSA usada pelo Sparkle para assinar atualizações
    var sparklePublicKey: String? = nil

    var id: String { url.path }
    var fileName: String { url.lastPathComponent }

    var displayVersion: String {
        if shortVersion.isEmpty { return buildVersion }
        return shortVersion
    }
}

enum UpdateSource: String, Sendable {
    case recipe = "Receita"
    case appStore = "App Store"
    case sparkle = "Sparkle"
    case electron = "Electron"
    case homebrew = "Homebrew"
}

/// Versão mais recente encontrada em alguma fonte.
struct AvailableVersion: Hashable, Sendable {
    let version: String
    let source: UpdateSource
    /// Se é mais nova que a instalada
    let isNewer: Bool
    /// Link direto do instalador (dmg/zip/pkg)
    var downloadURL: URL?
    /// Página do app (ex.: App Store, site)
    var pageURL: URL?
    var releaseNotesURL: URL?
    /// Token do Homebrew Cask, quando a fonte for Homebrew
    var caskToken: String?
    /// SHA-256 esperado do arquivo baixado (Homebrew)
    var sha256: String?
    /// Assinatura EdDSA do arquivo (Sparkle, sparkle:edSignature)
    var edSignature: String?
    /// SHA-512 em base64 (electron-updater)
    var sha512: String?
    /// A fonte tem uma versão MAIS ANTIGA que a instalada (fonte desatualizada)
    var isOlder: Bool = false
}

enum CheckStatus: Hashable, Sendable {
    case pending
    case checking
    case upToDate(AvailableVersion)
    case updateAvailable(AvailableVersion)
    /// O app se atualiza sozinho por um mecanismo próprio (ex.: Microsoft AutoUpdate)
    case managed(String)
    /// App compilado neste Mac (bundle ID "local.…"): não há versão publicada
    case local(String)
    case unknown(String)

    var available: AvailableVersion? {
        switch self {
        case .upToDate(let v), .updateAvailable(let v): return v
        default: return nil
        }
    }

    var isUnknown: Bool {
        if case .unknown = self { return true }
        return false
    }

    var hasUpdate: Bool {
        if case .updateAvailable = self { return true }
        return false
    }

    /// Ordem de exibição: atualizações primeiro
    var sortRank: Int {
        switch self {
        case .updateAvailable: return 0
        case .checking, .pending: return 1
        case .upToDate: return 2
        case .managed, .local: return 3
        case .unknown: return 4
        }
    }
}

enum InstallState: Hashable {
    case idle
    case downloading(Double)
    case verifying
    case installing
    case waitingForInstaller
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .downloading, .verifying, .installing: return true
        default: return false
        }
    }
}

struct AppEntry: Identifiable, Hashable {
    var app: InstalledApp
    var status: CheckStatus
    var id: String { app.id }
}
