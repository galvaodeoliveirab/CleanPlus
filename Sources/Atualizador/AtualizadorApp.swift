import SwiftUI


struct AtualizadorApp: App {
    @StateObject private var model = UpdatesModel()

    var body: some Scene {
        Window("Atualizador", id: "main") {
            ContentView()
                .environmentObject(model)
        }
        .defaultSize(width: 900, height: 620)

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
