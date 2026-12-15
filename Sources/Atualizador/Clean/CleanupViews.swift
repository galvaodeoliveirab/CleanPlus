import AppKit
import SwiftUI

// MARK: - Limpeza

@MainActor
final class JunkModel: ObservableObject {
    enum Phase { case idle, scanning, review, cleaning, done(JunkCleaner.Result) }
    @Published var phase: Phase = .idle
    @Published var categories: [JunkCategory] = []

    var totalBytes: Int64 { categories.map(\.totalBytes).reduce(0, +) }
    var selectedBytes: Int64 { categories.map(\.selectedBytes).reduce(0, +) }
    var selectedItems: [JunkItem] { categories.flatMap { $0.items.filter(\.selected) } }

    func scan() {
        if case .scanning = phase { return }
        phase = .scanning
        Task {
            let found = await Task.detached { await JunkScanner.scan() }.value
            categories = found
            phase = .review
        }
    }

    func clean() {
        let chosen = selectedItems
        guard !chosen.isEmpty else { return }
        phase = .cleaning
        Task {
            let result = await Task.detached { JunkCleaner.clean(chosen) }.value
            phase = .done(result)
        }
    }

    func setAll(_ kind: JunkCategory.Kind, _ on: Bool) {
        guard let c = categories.firstIndex(where: { $0.kind == kind }) else { return }
        for i in categories[c].items.indices { categories[c].items[i].selected = on }
    }
}

struct CleanupView: View {
    @EnvironmentObject var junk: JunkModel
    @EnvironmentObject var updates: UpdatesModel
    @EnvironmentObject var dashboard: DashboardModel
    @State private var expanded: Set<JunkCategory.Kind> = []
    @State private var confirm = false
    @State private var confirmTrash = false

    var body: some View {
        VStack(spacing: 0) {
            if !FullDiskAccess.isGranted { FullDiskBanner() }
            content
        }
        .navigationTitle("Limpeza")
        .toolbar {
            ToolbarItem {
                Button { updates.startOrphanScan() } label: {
                    Label("Sobras de apps removidos", systemImage: "puzzlepiece.extension")
                }
                .help("Procurar arquivos deixados por apps que você já removeu")
            }
            ToolbarItem {
                Button { junk.scan() } label: { Label("Analisar de novo", systemImage: "arrow.clockwise") }
                    .disabled({ if case .scanning = junk.phase { return true }; return false }())
            }
        }
        .confirmationDialog("Mover \(junk.selectedItems.count) itens (\(Bytes.format(junk.selectedBytes))) para o Lixo?",
                            isPresented: $confirm) {
            Button("Mover para o Lixo", role: .destructive) { junk.clean() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Os apps recriam os caches quando precisarem. Tudo fica no Lixo até você esvaziá-lo.")
        }
        .confirmationDialog("Esvaziar o Lixo?", isPresented: $confirmTrash) {
            Button("Esvaziar Lixo", role: .destructive) {
                Task { await dashboard.emptyTrash(); junk.phase = .idle }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Tudo o que está no Lixo, inclusive o que já estava lá antes, será apagado de vez.")
        }
    }

    @ViewBuilder private var content: some View {
        switch junk.phase {
        case .idle:
            VStack(spacing: 16) {
                Image(systemName: "sparkles").font(.system(size: 52, weight: .light)).foregroundStyle(Color.accentColor)
                Text("Limpeza do Mac").font(.title2.weight(.semibold))
                Text("Procura caches, logs, arquivos de desenvolvimento e instaladores esquecidos.\nNada é removido sem você revisar.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Analisar") { junk.scan() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .scanning:
            VStack(spacing: 12) {
                ProgressView()
                Text("Medindo caches, logs e pastas de desenvolvimento…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .review:
            if junk.categories.isEmpty {
                ContentUnavailableView("Tudo limpo", systemImage: "checkmark.seal", description: Text("Nada para limpar agora."))
            } else {
                review
            }
        case .cleaning:
            VStack(spacing: 12) {
                ProgressView()
                Text("Movendo para o Lixo…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done(let r):
            result(r)
        }
    }

    private var review: some View {
        VStack(spacing: 0) {
            List {
                ForEach($junk.categories) { $cat in
                    Section {
                        DisclosureGroup(isExpanded: binding(for: cat.kind)) {
                            ForEach($cat.items) { $item in JunkRow(item: $item) }
                        } label: {
                            categoryHeader(cat)
                        }
                    }
                }
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Text("\(junk.selectedItems.count) itens marcados · \(Bytes.format(junk.selectedBytes))")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Limpar \(Bytes.format(junk.selectedBytes))") { confirm = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(junk.selectedItems.isEmpty)
            }
            .padding(16)
        }
    }

    private func categoryHeader(_ cat: JunkCategory) -> some View {
        let all = cat.items.allSatisfy(\.selected)
        let none = !cat.items.contains(where: \.selected)
        return HStack(spacing: 12) {
            TriStateCheckbox(state: all ? .on : none ? .off : .mixed) { junk.setAll(cat.kind, !all) }
            Image(systemName: cat.icon).font(.title3).foregroundStyle(Color.accentColor).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(cat.title).fontWeight(.medium)
                Text(cat.explanation).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Bytes.format(cat.selectedBytes)).monospacedDigit().fontWeight(.medium)
                Text("de \(Bytes.format(cat.totalBytes))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func binding(for kind: JunkCategory.Kind) -> Binding<Bool> {
        Binding(get: { expanded.contains(kind) },
                set: { if $0 { expanded.insert(kind) } else { expanded.remove(kind) } })
    }

    private func result(_ r: JunkCleaner.Result) -> some View {
        VStack(spacing: 14) {
            Image(systemName: r.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 48)).foregroundStyle(r.failures.isEmpty ? .green : .orange)
            Text("\(Bytes.format(r.movedBytes)) foram para o Lixo").font(.title2.weight(.semibold))
            Text("O espaço só é liberado de verdade quando o Lixo é esvaziado.").foregroundStyle(.secondary)
            HStack {
                Button("Esvaziar Lixo agora") { confirmTrash = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(dashboard.isEmptyingTrash)
                Button("Analisar de novo") { junk.scan() }
            }
            if !r.failures.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(r.failures.count) itens ficaram no lugar:").fontWeight(.medium)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(r.failures, id: \.path) { f in
                                Text("\(f.path.abbreviatingHome) — \(f.reason)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxHeight: 140)
                }
                .padding(.horizontal, 40)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct JunkRow: View {
    @Binding var item: JunkItem

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $item.selected).labelsHidden().toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1)
                Text(item.detail).font(.caption)
                    .foregroundStyle(item.detail.contains("aberto") ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(Bytes.format(item.size)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            RevealButton(url: item.url)
        }
        .padding(.leading, 28)
    }
}

struct RevealButton: View {
    let url: URL
    var body: some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "magnifyingglass") }
            .buttonStyle(.borderless)
            .help("Mostrar no Finder")
    }
}

struct FullDiskBanner: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text("Sem Acesso Total ao Disco, o macOS esconde algumas pastas (como o cache do Safari) e o tamanho do Lixo.")
                .font(.callout)
            Spacer()
            Button("Liberar") { FullDiskAccess.openSettings() }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }
}

// MARK: - Arquivos grandes

@MainActor
final class LargeFilesModel: ObservableObject {
    @Published var files: [LargeFile] = []
    @Published var isScanning = false
    @Published var scanned = false
    @Published var minMB = 100
    @Published var lastResult: JunkCleaner.Result?

    var selected: [LargeFile] { files.filter(\.selected) }

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        lastResult = nil
        let min = Int64(minMB) * 1_000_000
        Task {
            files = await Task.detached { await LargeFileScanner.scan(minBytes: min) }.value
            isScanning = false
            scanned = true
        }
    }

    func trashSelected() {
        let chosen = selected.map { JunkItem(url: $0.url, name: $0.url.lastPathComponent, detail: "", size: $0.size, selected: true) }
        let r = JunkCleaner.clean(chosen)
        let gone = Set(chosen.map(\.url.path)).subtracting(r.failures.map(\.path))
        files.removeAll { gone.contains($0.url.path) }
        lastResult = r
    }
}

struct LargeFilesView: View {
    enum Show: String, CaseIterable, Identifiable {
        case suggested = "Sugestões", all = "Todos"
        var id: String { rawValue }
    }

    @EnvironmentObject var model: LargeFilesModel
    @State private var show: Show = .suggested
    @State private var kind: LargeFile.Kind?
    @State private var confirm = false
    @State private var sortOrder = [KeyPathComparator(\LargeFile.size, order: .reverse)]

    private var visible: [LargeFile] {
        model.files
            .filter { show == .all || $0.advice.level != .review }
            .filter { kind == nil || $0.kind == kind }
            .sorted(using: sortOrder)
    }

    private func isSelected(_ f: LargeFile) -> Binding<Bool> {
        Binding(get: { model.files.first { $0.id == f.id }?.selected ?? false },
                set: { v in if let i = model.files.firstIndex(where: { $0.id == f.id }) { model.files[i].selected = v } })
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.isScanning {
                VStack(spacing: 12) { ProgressView(); Text("Procurando arquivos grandes na sua pasta…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.scanned {
                intro
            } else {
                summary
                Divider()
                if visible.isEmpty {
                    ContentUnavailableView(show == .suggested ? "Nenhuma sugestão" : "Nada encontrado",
                                           systemImage: "checkmark.seal",
                                           description: Text(show == .suggested
                                                             ? "Nenhum arquivo grande parece sobrar. Veja “Todos” para conferir o resto."
                                                             : "Nenhum arquivo acima de \(model.minMB) MB."))
                } else {
                    table
                }
                footer
            }
        }
        .navigationTitle("Arquivos grandes")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Mostrar", selection: $show) { ForEach(Show.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .disabled(!model.scanned)
            }
            ToolbarItem {
                Picker("Tamanho mínimo", selection: $model.minMB) {
                    Text("50 MB").tag(50); Text("100 MB").tag(100); Text("500 MB").tag(500); Text("1 GB").tag(1000)
                }
                .onChange(of: model.minMB) { if model.scanned { model.scan() } }
            }
            ToolbarItem {
                Button { model.scan() } label: { Label("Procurar", systemImage: "arrow.clockwise") }
                    .disabled(model.isScanning)
            }
        }
        .confirmationDialog("Mover \(model.selected.count) arquivos (\(Bytes.format(model.selected.map(\.size).reduce(0, +)))) para o Lixo?",
                            isPresented: $confirm) {
            Button("Mover para o Lixo", role: .destructive) { model.trashSelected() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Dá para recuperar do Lixo enquanto ele não for esvaziado.")
        }
    }

    private var intro: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.viewfinder").font(.system(size: 52, weight: .light)).foregroundStyle(Color.accentColor)
            Text("Arquivos grandes e esquecidos").font(.title2.weight(.semibold))
            Text("Cada arquivo vem com uma recomendação: instaladores já usados e compactados já extraídos\naparecem como seguros; arquivos seus só são sugeridos se estão esquecidos há muito tempo.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Procurar") { model.scan() }.buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var summary: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(nil, "Todos os tipos", "square.grid.2x2", model.files.filter { show == .all || $0.advice.level != .review })
                ForEach(LargeFile.Kind.allCases, id: \.self) { k in
                    let list = model.files.filter { $0.kind == k && (show == .all || $0.advice.level != .review) }
                    if !list.isEmpty { chip(k, k.rawValue, k.icon, list) }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }

    private func chip(_ k: LargeFile.Kind?, _ title: String, _ icon: String, _ list: [LargeFile]) -> some View {
        Button { kind = k } label: {
            Label("\(title) · \(Bytes.format(list.map(\.size).reduce(0, +)))", systemImage: icon)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(kind == k ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var table: some View {
        Table(visible, sortOrder: $sortOrder) {
            TableColumn("") { f in Toggle("", isOn: isSelected(f)).labelsHidden().toggleStyle(.checkbox) }
                .width(22)
            TableColumn("Arquivo", value: \.url.lastPathComponent) { f in
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: f.url.path)).resizable().frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text(f.url.deletingLastPathComponent().path.abbreviatingHome)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .help(f.url.path)
            }
            .width(min: 200, ideal: 300)
            TableColumn("Recomendação", value: \.advice.level.rawValue) { f in AdviceLabel(advice: f.advice) }
                .width(min: 180, ideal: 240)
            TableColumn("Último uso", value: \.lastUsedSort) { f in
                Text(f.lastUsed.map { $0.formatted(date: .numeric, time: .omitted) } ?? "—")
                    .foregroundStyle(.secondary)
            }
            .width(80)
            TableColumn("Tamanho", value: \.size) { f in
                Text(Bytes.format(f.size)).monospacedDigit()
            }
            .width(80)
            TableColumn("") { f in
                HStack(spacing: 6) {
                    Button { NSWorkspace.shared.open(f.url) } label: { Image(systemName: "eye") }
                        .buttonStyle(.borderless).help("Abrir")
                    RevealButton(url: f.url)
                }
            }
            .width(50)
        }
    }

    private var footer: some View {
        HStack {
            if let r = model.lastResult {
                Label("\(r.movedCount) no Lixo (\(Bytes.format(r.movedBytes)))", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
                if !r.failures.isEmpty { Text("· \(r.failures.count) não saíram").foregroundStyle(.orange) }
            } else {
                Text("\(model.selected.count) marcados · \(Bytes.format(model.selected.map(\.size).reduce(0, +)))")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Marcar os seguros") {
                for i in model.files.indices where model.files[i].advice.level == .safe { model.files[i].selected = true }
            }
            .disabled(!model.files.contains { $0.advice.level == .safe })
            Button("Mover para o Lixo") { confirm = true }
                .buttonStyle(.borderedProminent)
                .disabled(model.selected.isEmpty)
        }
        .padding(16)
    }
}

struct AdviceLabel: View {
    let advice: LargeFile.Advice
    var body: some View {
        let (icon, color): (String, Color) = switch advice.level {
        case .safe: ("checkmark.circle.fill", .green)
        case .likely: ("questionmark.circle.fill", .orange)
        case .review: ("eye.circle", .secondary)
        }
        return Label {
            Text(advice.text).lineLimit(2).font(.callout)
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
        .help(advice.text)
    }
}

// MARK: - Inicialização

@MainActor
final class StartupModel: ObservableObject {
    @Published var items: [StartupItem] = []
    @Published var isLoading = false
    @Published var error: String?

    func load() {
        isLoading = true
        Task {
            items = await Task.detached { StartupScanner.scan() }.value
            isLoading = false
        }
    }

    func remove(_ item: StartupItem) async {
        do {
            try await StartupScanner.remove(item)
            items.removeAll { $0.id == item.id }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct StartupView: View {
    @EnvironmentObject var model: StartupModel
    @State private var pending: StartupItem?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text("Serviços que abrem sozinhos com o Mac. Os marcados como “programa não existe” são sobras de apps removidos. Os itens de início de sessão comuns ficam nos Ajustes.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Abrir Itens de Início") { StartupScanner.openLoginItemsSettings() }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if model.isLoading && model.items.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.items.isEmpty {
                ContentUnavailableView("Nenhum serviço", systemImage: "checkmark.seal",
                                       description: Text("Nenhum app instalou serviços de inicialização."))
            } else {
                List {
                    let broken = model.items.filter(\.isBroken)
                    if !broken.isEmpty {
                        Section("Sobras (o programa não existe mais)") { ForEach(broken) { row($0) } }
                    }
                    Section("Serviços ativos") { ForEach(model.items.filter { !$0.isBroken }) { row($0) } }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Inicialização")
        .toolbar {
            ToolbarItem {
                Button { model.load() } label: { Label("Atualizar", systemImage: "arrow.clockwise") }
            }
        }
        .onAppear { if model.items.isEmpty { model.load() } }
        .confirmationDialog("Remover \(pending?.ownerName ?? "")?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { item in
            Button("Desligar e mover para o Lixo", role: .destructive) { Task { await model.remove(item) } }
            Button("Cancelar", role: .cancel) {}
        } message: { item in
            Text("O serviço \(item.label) para de abrir com o Mac.\(item.needsAdmin ? " O macOS vai pedir a senha de administrador." : "") Se o app ainda estiver instalado, ele pode recriá-lo.")
        }
        .alert("Não foi possível remover", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
    }

    private func row(_ item: StartupItem) -> some View {
        HStack(spacing: 12) {
            Group {
                if let app = item.ownerApp {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable()
                } else {
                    Image(systemName: "gearshape.2").resizable().scaledToFit().foregroundStyle(.secondary).padding(4)
                }
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.ownerName).fontWeight(.medium)
                    if item.isLoaded { Text("rodando").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.green.opacity(0.2), in: Capsule()) }
                }
                Text(item.label).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 8) {
                    Text(item.scope.rawValue)
                    if item.runAtLoad { Text("· abre no login") }
                    if item.keepAlive { Text("· fica sempre aberto") }
                    if item.isBroken { Text("· programa não existe").foregroundStyle(.orange) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            RevealButton(url: item.plist)
            Button("Remover…") { pending = item }
                .controlSize(.small)
        }
        .padding(.vertical, 3)
    }
}

/// Caixa de marcar com estado parcial (−), para grupos com só parte dos itens marcados
struct TriStateCheckbox: View {
    enum State { case on, off, mixed }
    let state: State
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: state == .on ? "checkmark.square.fill" : state == .mixed ? "minus.square.fill" : "square")
                .font(.system(size: 15))
                .foregroundStyle(state == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
        }
        .buttonStyle(.plain)
        .help(state == .on ? "Desmarcar todos" : "Marcar todos")
    }
}
