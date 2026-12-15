import AppKit
import SwiftUI

/// Tamanho e último uso de cada app, para a lista do desinstalador
@MainActor
final class AppUsageModel: ObservableObject {
    struct Info { var size: Int64?; var lastUsed: Date? }
    @Published var info: [String: Info] = [:]
    private var measuring = false

    func measure(_ apps: [InstalledApp]) {
        let missing = apps.filter { info[$0.id] == nil }
        guard !measuring, !missing.isEmpty else { return }
        measuring = true
        Task {
            await withTaskGroup(of: (String, Info).self) { group in
                for app in missing {
                    group.addTask {
                        let size = LeftoverScanner.allocatedSize(app.url)
                        let used = NSMetadataItem(url: app.url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date
                        return (app.id, Info(size: size, lastUsed: used))
                    }
                }
                for await (id, i) in group { info[id] = i }
            }
            measuring = false
        }
    }
}

struct UninstallListView: View {
    enum Sort: String, CaseIterable, Identifiable {
        case name = "Nome", size = "Tamanho", lastUsed = "Menos usados"
        var id: String { rawValue }
    }

    @EnvironmentObject var updates: UpdatesModel
    @EnvironmentObject var usage: AppUsageModel
    @State private var search = ""
    @State private var sort: Sort = .size

    private var apps: [InstalledApp] {
        let list = updates.entries.map(\.app)
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        switch sort {
        case .name:
            return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .size:
            return list.sorted { (usage.info[$0.id]?.size ?? 0) > (usage.info[$1.id]?.size ?? 0) }
        case .lastUsed:
            return list.sorted { (usage.info[$0.id]?.lastUsed ?? .distantPast) < (usage.info[$1.id]?.lastUsed ?? .distantPast) }
        }
    }

    private var totalSize: Int64 { updates.entries.compactMap { usage.info[$0.id]?.size }.reduce(0, +) }

    var body: some View {
        VStack(spacing: 0) {
            leftoversBanner
            Divider()
            if updates.entries.isEmpty {
                ProgressView("Lendo os apps instalados…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(apps) { app in row(app) }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
            }
            Divider()
            HStack {
                Text("\(updates.entries.count) apps · \(Bytes.format(totalSize))").foregroundStyle(.secondary)
                Spacer()
                Text("O desinstalador remove o app e as pastas que ele deixa no sistema. Tudo vai para o Lixo.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .navigationTitle("Desinstalar")
        .searchable(text: $search, prompt: "Buscar app")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Ordenar", selection: $sort) { ForEach(Sort.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
            }
        }
        .onAppear { usage.measure(updates.entries.map(\.app)) }
        .onChange(of: updates.entries.count) { usage.measure(updates.entries.map(\.app)) }
    }

    private var leftoversBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "puzzlepiece.extension").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Sobras de apps já removidos").fontWeight(.medium)
                Text("Apps apagados arrastando para o Lixo costumam deixar pastas em ~/Library. Procure e remova o que sobrou.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Procurar sobras") { updates.startOrphanScan() }
        }
        .padding(16)
    }

    private func row(_ app: InstalledApp) -> some View {
        let i = usage.info[app.id]
        let stale = i?.lastUsed.map { Date().timeIntervalSince($0) > 180 * 86_400 } ?? false
        let isSelf = app.bundleID == Bundle.main.bundleIdentifier
        return HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).fontWeight(.medium)
                HStack(spacing: 6) {
                    Text(app.displayVersion)
                    if let used = i?.lastUsed {
                        Text("· aberto \(used.formatted(.relative(presentation: .named)))")
                            .foregroundStyle(stale ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    } else if i != nil {
                        Text("· sem registro de uso")
                    }
                    if app.isFromAppStore { Text("· App Store") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(i?.size.map(Bytes.format) ?? "…").monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
            RevealButton(url: app.url)
            Button("Desinstalar…") {
                if let e = updates.entries.first(where: { $0.id == app.id }) { updates.startUninstall(e) }
            }
            .controlSize(.small)
            .disabled(isSelf)
        }
        .padding(.vertical, 3)
    }
}
