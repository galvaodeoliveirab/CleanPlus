import SwiftUI

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case overview, updates, uninstall, cleanup, largeFiles, startup, maintenance
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Visão geral"
        case .updates: return "Atualizações"
        case .uninstall: return "Desinstalar"
        case .cleanup: return "Limpeza"
        case .largeFiles: return "Arquivos grandes"
        case .startup: return "Inicialização"
        case .maintenance: return "Manutenção"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .updates: return "arrow.down.circle"
        case .uninstall: return "trash.square"
        case .cleanup: return "sparkles"
        case .largeFiles: return "doc.viewfinder"
        case .startup: return "power"
        case .maintenance: return "wrench.and.screwdriver"
        }
    }
}

struct RootView: View {
    @EnvironmentObject var updates: UpdatesModel
    @EnvironmentObject var junk: JunkModel
    @SceneStorage("secao") private var stored: SidebarItem = .overview
    @State private var selection: SidebarItem? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    row(.overview)
                }
                Section("Apps") {
                    row(.updates, badge: updates.updatesCount)
                    row(.uninstall)
                    row(.startup)
                }
                Section("Espaço") {
                    row(.cleanup)
                    row(.largeFiles)
                }
                Section("Sistema") {
                    row(.maintenance)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            switch selection ?? .overview {
            case .overview: DashboardView(selection: $selection)
            case .updates: UpdatesView()
            case .uninstall: UninstallListView()
            case .cleanup: CleanupView()
            case .largeFiles: LargeFilesView()
            case .startup: StartupView()
            case .maintenance: MaintenanceView()
            }
        }
        .sheet(item: $updates.uninstallSession) { session in
            UninstallSheet(session: session) { changed in updates.closeUninstall(changed: changed) }
                .interactiveDismissDisabled()
        }
        .frame(minWidth: 980, minHeight: 600)
        .onAppear { selection = stored }
        .onChange(of: selection) { if let s = selection { stored = s } }
    }

    private func row(_ item: SidebarItem, badge: Int = 0) -> some View {
        Label(item.title, systemImage: item.icon)
            .badge(badge)
            .tag(item)
    }
}
