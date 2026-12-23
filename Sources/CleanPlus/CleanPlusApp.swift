import SwiftUI

/// Reabre a janela pelo ícone do Dock. O item da barra de menus mantém o app rodando com a janela
/// fechada, e nesse caso o SwiftUI não a traz de volta sozinho.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Preenchido quando a janela principal aparece, com o `openWindow` do SwiftUI
    @MainActor static var openMainWindow: (() -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // não usa hasVisibleWindows: as janelas do item da barra de menus podem contar como visíveis
        if let minimized = sender.windows.first(where: { $0.isMiniaturized }) {
            minimized.deminiaturize(nil)
        } else if let open = Self.openMainWindow {
            open()
        } else {
            return true
        }
        // depois que o SwiftUI criar a janela: antes disso não há o que trazer para a frente
        DispatchQueue.main.async {
            sender.activate(ignoringOtherApps: true)
            sender.windows.first { $0.canBecomeMain && $0.isVisible }?.makeKeyAndOrderFront(nil)
        }
        return false
    }
}

struct CleanPlusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var model = UpdatesModel()
    @StateObject private var dashboard = DashboardModel()
    @StateObject private var junk = JunkModel()
    @StateObject private var largeFiles = LargeFilesModel()
    @StateObject private var startup = StartupModel()
    @StateObject private var maintenance = MaintenanceModel()
    @StateObject private var usage = AppUsageModel()

    var body: some Scene {
        Window("Clean+", id: "main") {
            RootView()
                .onAppear { AppDelegate.openMainWindow = { openWindow(id: "main") } }
                .environmentObject(model)
                .environmentObject(dashboard)
                .environmentObject(junk)
                .environmentObject(largeFiles)
                .environmentObject(startup)
                .environmentObject(maintenance)
                .environmentObject(usage)
        }
        .defaultSize(width: 1100, height: 720)

        MenuBarExtra {
            MenuBarContent()
                .environmentObject(model)
        } label: {
            if model.updatesCount > 0 {
                Label("\(model.updatesCount)", systemImage: "arrow.down.circle.fill")
                    .labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
        }
    }
}
