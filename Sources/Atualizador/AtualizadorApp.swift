import SwiftUI


struct AtualizadorApp: App {
    @StateObject private var model = UpdatesModel()
    @StateObject private var dashboard = DashboardModel()
    @StateObject private var junk = JunkModel()
    @StateObject private var largeFiles = LargeFilesModel()
    @StateObject private var startup = StartupModel()
    @StateObject private var maintenance = MaintenanceModel()
    @StateObject private var usage = AppUsageModel()

    var body: some Scene {
        Window("Atualizador", id: "main") {
            RootView()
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
