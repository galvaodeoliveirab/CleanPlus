import AppKit
import Foundation
import UserNotifications

@MainActor
final class UpdatesModel: ObservableObject {
    @Published var entries: [AppEntry] = []
    @Published var isChecking = false
    @Published var lastChecked: Date?
    @Published var installStates: [String: InstallState] = [:]
    /// Apps instalados desde a última verificação que o Atualizador não sabe atualizar
    @Published var newUnknownApps: [String] = []
    /// Desinstalação / limpeza aberta na tela
    @Published var uninstallSession: UninstallSession?

    private var timer: Timer?
    private static let interval: TimeInterval = 6 * 60 * 60

    var updatesCount: Int { entries.filter { $0.status.hasUpdate }.count }

    var progress: (done: Int, total: Int) {
        let done = entries.filter {
            switch $0.status { case .pending, .checking: return false; default: return true }
        }.count
        return (done, entries.count)
    }

    init() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    func refresh() async {
        guard !isChecking else { return }
        isChecking = true
        defer {
            isChecking = false
            lastChecked = Date()
        }

        // O próprio Atualizador não entra na lista de atualizações
        let apps = await Task.detached { AppScanner.scan() }.value.filter { $0.bundleID != AppScanner.ownBundleID }
        entries = apps.map { AppEntry(app: $0, status: .checking) }

        await withTaskGroup(of: (String, CheckStatus).self) { group in
            var iterator = apps.makeIterator()
            let maxConcurrent = 8

            func addNext() {
                guard let app = iterator.next() else { return }
                group.addTask { (app.id, await UpdateChecker.check(app)) }
            }
            for _ in 0..<maxConcurrent { addNext() }

            for await (id, status) in group {
                if let i = entries.firstIndex(where: { $0.id == id }) {
                    entries[i].status = status
                }
                addNext()
            }
        }
        detectNewUnknownApps()
    }

    // MARK: - Apps novos sem fonte

    private static let knownKey = "bundlesConhecidos"

    /// Compara com os apps da verificação anterior e avisa sobre apps novos sem fonte.
    private func detectNewUnknownApps() {
        let defaults = UserDefaults.standard
        let known = Set(defaults.stringArray(forKey: Self.knownKey) ?? [])
        let current = Set(entries.map(\.app.bundleID))
        defaults.set(Array(known.union(current)), forKey: Self.knownKey)
        guard !known.isEmpty else { return } // primeira execução: só memoriza

        let fresh = entries.filter { !known.contains($0.app.bundleID) && $0.status.isUnknown }
        guard !fresh.isEmpty else { return }
        newUnknownApps = fresh.map(\.app.name)

        let content = UNMutableNotificationContent()
        content.title = fresh.count == 1
            ? "\(fresh[0].app.name) não tem fonte de atualização"
            : "\(fresh.count) apps novos sem fonte de atualização"
        content.body = "O Clean+ ainda não sabe como atualizar \(newUnknownApps.joined(separator: ", ")). Clique com o botão direito no app e escolha “Copiar dados para criar receita”."
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func dismissNewUnknown() { newUnknownApps = [] }

    /// Copia um resumo técnico do app (para pedir/criar uma receita)
    func copyRecipeInfo(_ entry: AppEntry) {
        let app = entry.app
        let status = entry.status
        Task.detached {
            let text = RecipeHelper.report(for: app, status: status)
            await MainActor.run {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }

    func openRecipesFile() {
        RecipeSource.ensureUserFile()
        NSWorkspace.shared.open(RecipeSource.userFile)
    }

    // MARK: - Instalação

    func installState(_ entry: AppEntry) -> InstallState {
        installStates[entry.id] ?? .idle
    }

    /// Apps que dá para atualizar sem sair do Atualizador
    var installable: [AppEntry] {
        entries.filter { e in
            guard case .updateAvailable(let v) = e.status else { return false }
            return v.source != .appStore && v.downloadURL != nil
        }
    }

    var isInstallingAny: Bool { installStates.values.contains(where: \.isBusy) }

    /// Atualiza tudo o que dá direto daqui; o que é da App Store abre na página de atualizações da loja
    func installAll() async {
        if hasAppStoreUpdates { openAppStoreUpdates() }
        for entry in installable where !installState(entry).isBusy {
            await install(entry)
        }
    }

    /// Botão "Atualizar todos": mostra quando há algo a atualizar aqui ou na App Store
    var updateAllCount: Int { installable.count + (hasAppStoreUpdates ? 1 : 0) }

    var hasAppStoreApps: Bool { entries.contains { $0.app.isFromAppStore } }

    var hasAppStoreUpdates: Bool {
        entries.contains { e in
            guard case .updateAvailable(let v) = e.status else { return false }
            return v.source == .appStore
        }
    }

    /// A App Store não deixa outro app instalar atualizações dela: abre a aba Atualizações,
    /// onde o "Atualizar Tudo" pega inclusive os apps universais (WhatsApp, Kindle…)
    func openAppStoreUpdates() {
        if let url = URL(string: "macappstore://showUpdatesPage") { NSWorkspace.shared.open(url) }
    }

    func install(_ entry: AppEntry) async {
        guard case .updateAvailable(let version) = entry.status else { return }
        if version.source == .appStore || version.downloadURL == nil {
            performUpdate(entry)
            return
        }
        guard !installState(entry).isBusy else { return }

        let running = NSRunningApplication.runningApplications(withBundleIdentifier: entry.app.bundleID)
        if !running.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Fechar \(entry.app.name) para atualizar?"
            alert.informativeText = "O app será fechado, atualizado para a versão \(version.version) e aberto de novo. Salve o que estiver fazendo nele antes."
            alert.addButton(withTitle: "Fechar e atualizar")
            alert.addButton(withTitle: "Cancelar")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        let id = entry.id
        installStates[id] = .downloading(0)
        let installer = Installer(app: entry.app, version: version) { phase in
            Task { @MainActor [weak self] in
                guard let self, self.installStates[id]?.isBusy == true else { return }
                switch phase {
                case .downloading(let p): self.installStates[id] = .downloading(p)
                case .verifying: self.installStates[id] = .verifying
                case .installing: self.installStates[id] = .installing
                }
            }
        }

        do {
            let outcome = try await installer.run()
            switch outcome {
            case .installed, .verifiedOnly:
                installStates[id] = nil
                await recheck(id)
            case .openedPackage:
                installStates[id] = .waitingForInstaller
            }
        } catch {
            installStates[id] = .failed(error.localizedDescription)
        }
    }

    /// Relê o app do disco e consulta de novo
    func recheck(_ id: String) async {
        guard let i = entries.firstIndex(where: { $0.id == id }),
              let app = AppScanner.read(appAt: entries[i].app.url) else { return }
        entries[i].app = app
        entries[i].status = .checking
        let status = await UpdateChecker.check(app)
        if let j = entries.firstIndex(where: { $0.id == id }) { entries[j].status = status }
    }

    func openAppManagementSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Desinstalar

    func startUninstall(_ entry: AppEntry) {
        guard entry.app.bundleID != Bundle.main.bundleIdentifier else { return }
        let s = UninstallSession(kind: .app(entry.app))
        uninstallSession = s
        s.scan(installed: entries.map(\.app))
    }

    func startOrphanScan() {
        let s = UninstallSession(kind: .orphans)
        uninstallSession = s
        s.scan(installed: entries.map(\.app))
    }

    func closeUninstall(changed: Bool) {
        let session = uninstallSession
        uninstallSession = nil
        guard changed, case .app(let app)? = session?.kind else { return }
        // app removido: some da lista
        if !FileManager.default.fileExists(atPath: app.url.path) {
            entries.removeAll { $0.id == app.id }
        }
    }

    // MARK: - Ações

    func performUpdate(_ entry: AppEntry) {
        guard let v = entry.status.available else { return }
        switch v.source {
        case .appStore:
            if let url = v.pageURL { NSWorkspace.shared.open(url) }
        case .sparkle, .homebrew, .electron, .recipe:
            if let url = v.downloadURL ?? v.pageURL { NSWorkspace.shared.open(url) }
        }
    }

    func openApp(_ entry: AppEntry) {
        NSWorkspace.shared.openApplication(at: entry.app.url, configuration: .init())
    }

    func revealInFinder(_ entry: AppEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([entry.app.url])
    }

    func open(_ url: URL?) {
        if let url { NSWorkspace.shared.open(url) }
    }

    func copyBrewCommand(_ token: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("brew upgrade --cask \(token)", forType: .string)
    }
}
