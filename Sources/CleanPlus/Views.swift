import AppKit
import SwiftUI

enum Filter: String, CaseIterable, Identifiable {
    case updates = "Com atualização"
    case unknown = "Sem fonte"
    case all = "Todos"
    var id: String { rawValue }
}

struct UpdatesView: View {
    @EnvironmentObject var model: UpdatesModel
    @State private var filter: Filter = .all
    @State private var search = ""

    private var visible: [AppEntry] {
        model.entries
            .filter {
                switch filter {
                case .all: return true
                case .updates: return $0.status.hasUpdate
                case .unknown: return $0.status.isUnknown
                }
            }
            .filter { search.isEmpty || $0.app.name.localizedCaseInsensitiveContains(search) }
            .sorted {
                if $0.status.sortRank != $1.status.sortRank { return $0.status.sortRank < $1.status.sortRank }
                return $0.app.name.localizedCaseInsensitiveCompare($1.app.name) == .orderedAscending
            }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !model.newUnknownApps.isEmpty { newAppsBanner }
            Divider()
            if visible.isEmpty && !model.isChecking {
                ContentUnavailableView(
                    filter == .all ? "Nenhum app" : "Tudo certo",
                    systemImage: filter == .all ? "app.dashed" : "checkmark.seal",
                    description: Text(filter == .updates ? "Nenhum app precisa de atualização."
                                      : filter == .unknown ? "O Clean+ sabe atualizar todos os seus apps." : "")
                )
            } else {
                List(visible) { entry in
                    AppRow(entry: entry)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .searchable(text: $search, prompt: "Buscar app")
        .navigationTitle("Atualizações")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Filtro", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItem {
                Button {
                    model.startOrphanScan()
                } label: {
                    Label("Limpar sobras", systemImage: "puzzlepiece.extension")
                }
                .help("Procurar arquivos deixados por apps que você já removeu")
            }
            ToolbarItem {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label("Verificar", systemImage: "arrow.clockwise")
                }
                .disabled(model.isChecking)
                .keyboardShortcut("r")
            }
        }
    }

    private var newAppsBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkle.magnifyingglass").foregroundStyle(.orange)
            Text("App novo sem fonte de atualização: \(model.newUnknownApps.joined(separator: ", "))")
                .lineLimit(2)
            Spacer()
            Button("Ver") { filter = .unknown }
            Button { model.dismissNewUnknown() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    private var header: some View {
        HStack(spacing: 10) {
            if model.isChecking {
                ProgressView().controlSize(.small)
                let p = model.progress
                Text("Verificando \(p.done) de \(p.total) apps…")
            } else {
                Image(systemName: model.updatesCount > 0 ? "arrow.down.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(model.updatesCount > 0 ? Color.accentColor : .green)
                Text(model.updatesCount == 0
                     ? "Todos os apps estão atualizados"
                     : "\(model.updatesCount) atualização(ões) disponível(is)")
                    .fontWeight(.medium)
            }
            Spacer()
            if !model.isChecking && model.hasAppStoreApps {
                Button {
                    model.openAppStoreUpdates()
                } label: {
                    Label("App Store", systemImage: "bag")
                }
                .help("Abre as atualizações da App Store (WhatsApp, Kindle e outros apps da loja)")
            }
            if !model.isChecking && model.updateAllCount > 0 {
                Button("Atualizar todos") {
                    Task { await model.installAll() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isInstallingAny)
            }
            if let last = model.lastChecked, !model.isChecking {
                Text("Última verificação: \(last.formatted(date: .omitted, time: .shortened))")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct AppRow: View {
    @EnvironmentObject var model: UpdatesModel
    let entry: AppEntry

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.app.url.path))
                .resizable()
                .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.app.name).fontWeight(.medium)
                versionLine
            }

            Spacer()

            if let v = entry.status.available {
                SourceBadge(source: v.source)
            }
            actionView
                .frame(width: 170, alignment: .trailing)
        }
        .padding(.vertical, 4)
        .contextMenu { menu }
    }

    @ViewBuilder private var versionLine: some View {
        if case .failed(let message) = model.installState(entry) {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
                .help(message)
        } else {
            statusLine
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch entry.status {
        case .updateAvailable(let v):
            HStack(spacing: 4) {
                Text(entry.app.displayVersion)
                Image(systemName: "arrow.right")
                Text(v.version).foregroundStyle(Color.accentColor).fontWeight(.semibold)
            }
            .font(.caption)
        case .unknown(let reason):
            Text("\(entry.app.displayVersion) · \(reason)")
                .font(.caption)
                .foregroundStyle(reason.hasPrefix("Fonte desatualizada") ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        case .managed(let note), .local(let note):
            Text("\(entry.app.displayVersion) · \(note)")
                .font(.caption).foregroundStyle(.secondary)
        case .upToDate(let v) where v.isOlder:
            Text("\(entry.app.displayVersion) · mais nova que a do \(v.source.rawValue) (\(v.version))")
                .font(.caption).foregroundStyle(.secondary)
                .help("O app se atualizou antes de o catálogo acompanhar.")
        default:
            Text(entry.app.displayVersion)
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actionView: some View {
        switch model.installState(entry) {
        case .downloading(let p):
            VStack(alignment: .trailing, spacing: 2) {
                ProgressView(value: p).frame(width: 90)
                Text("Baixando \(Int(p * 100))%").font(.caption2).foregroundStyle(.secondary)
            }
        case .verifying:
            busy("Verificando…")
        case .installing:
            busy("Instalando…")
        case .waitingForInstaller:
            Text("Conclua no Instalador").font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            HStack(spacing: 6) {
                if message.contains("Gerenciamento de Apps") {
                    Button("Ajustes") { model.openAppManagementSettings() }.controlSize(.small)
                }
                Button("Tentar de novo") { Task { await model.install(entry) } }.controlSize(.small)
            }
        case .idle:
            statusAction
        }
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var statusAction: some View {
        switch entry.status {
        case .pending, .checking:
            ProgressView().controlSize(.small)
        case .updateAvailable(let v):
            Button(v.source == .appStore || v.downloadURL == nil ? "Abrir na loja" : "Atualizar") {
                Task { await model.install(entry) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .upToDate:
            Label("Em dia", systemImage: "checkmark")
                .font(.caption)
                .foregroundStyle(.green)
        case .managed(let note) where entry.app.isFromAppStore:
            Button("App Store") { model.openAppStoreUpdates() }
                .controlSize(.small)
                .help(note + ". Abre a aba Atualizações da App Store.")
        case .managed(let note):
            Label("Automático", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(note)
        case .local(let note):
            Label("Local", systemImage: "hammer")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(note + ". Para atualizar, recompile o projeto.")
        case .unknown:
            Image(systemName: "questionmark.circle")
                .foregroundStyle(.tertiary)
                .help("Não foi possível descobrir a versão mais recente. Clique com o botão direito para criar uma receita.")
        }
    }

    @ViewBuilder private var menu: some View {
        Button("Abrir app") { model.openApp(entry) }
        Button("Mostrar no Finder") { model.revealInFinder(entry) }
        if let v = entry.status.available {
            Divider()
            if v.downloadURL != nil { Button("Baixar versão \(v.version)") { model.open(v.downloadURL) } }
            if v.pageURL != nil { Button("Abrir página do app") { model.open(v.pageURL) } }
            if v.releaseNotesURL != nil { Button("Notas da versão") { model.open(v.releaseNotesURL) } }
            if let token = v.caskToken {
                Button("Copiar comando do Homebrew") { model.copyBrewCommand(token) }
            }
        }
        Divider()
        if entry.status.isUnknown {
            Button("Copiar dados para criar receita") { model.copyRecipeInfo(entry) }
        }
        Button("Abrir arquivo de receitas") { model.openRecipesFile() }
        Divider()
        Button("Desinstalar \(entry.app.name)…", role: .destructive) { model.startUninstall(entry) }
    }
}

struct SourceBadge: View {
    let source: UpdateSource
    var body: some View {
        Text(source.rawValue)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
            .foregroundStyle(.secondary)
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: UpdatesModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let updates = model.entries.filter { $0.status.hasUpdate }
        if model.isChecking {
            Text("Verificando…")
        } else if updates.isEmpty {
            Text("Todos os apps estão atualizados")
        } else {
            Text("\(updates.count) atualização(ões)")
            ForEach(updates) { entry in
                Button("\(entry.app.name)  \(entry.app.displayVersion) → \(entry.status.available?.version ?? "")") {
                    Task { await model.install(entry) }
                }
            }
            if model.installable.count > 1 || model.hasAppStoreUpdates {
                Divider()
                Button("Atualizar todos") { Task { await model.installAll() } }
                    .disabled(model.isInstallingAny)
            }
        }
        Divider()
        Button("Verificar agora") { Task { await model.refresh() } }
            .disabled(model.isChecking)
        Button("Abrir Clean+") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Sair") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
