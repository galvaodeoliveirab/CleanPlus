import AppKit
import SwiftUI

/// Uma desinstalação (ou limpeza de sobras) em andamento: busca, revisão e remoção.
@MainActor
final class UninstallSession: ObservableObject, Identifiable {
    enum Kind { case app(InstalledApp), orphans }
    enum Phase { case scanning, review, removing, done(RemovalResult), failed(String) }

    let id = UUID()
    let kind: Kind
    @Published var phase: Phase = .scanning
    @Published var plan: UninstallPlan?
    @Published var items: [Leftover] = []
    let hasFullDiskAccess = FullDiskAccess.isGranted

    init(kind: Kind) { self.kind = kind }

    var title: String {
        switch kind {
        case .app(let a): return "Desinstalar \(a.name)"
        case .orphans: return "Sobras de apps removidos"
        }
    }

    var selected: [Leftover] { items.filter(\.selected) }
    var selectedBytes: Int64 { selected.compactMap(\.size).reduce(0, +) }
    var needsAdmin: Bool { selected.contains(where: \.isSystem) || !(plan?.pkgReceipts.isEmpty ?? true) }
    var groups: [String] {
        var seen: [String] = []
        for i in items where !seen.contains(i.group) { seen.append(i.group) }
        return seen
    }

    func scan(installed: [InstalledApp]) {
        let kind = self.kind
        Task {
            let plan: UninstallPlan = await Task.detached {
                switch kind {
                case .app(let app): return await LeftoverScanner.plan(for: app, installed: installed)
                case .orphans: return await LeftoverScanner.orphanPlan()
                }
            }.value
            self.plan = plan
            self.items = plan.items
            self.phase = .review
        }
    }

    func setGroup(_ group: String, selected: Bool) {
        for i in items.indices where items[i].group == group { items[i].selected = selected }
    }

    /// Itens marcados que o macOS protege (só saem com Acesso Total ao Disco)
    var protectedSelectedCount: Int {
        FullDiskAccess.isGranted ? 0 : selected.filter(\.isProtectedByMacOS).count
    }

    /// Tenta de novo só o que falhou (ex.: depois de liberar o Acesso Total ao Disco)
    func retryFailed(_ previous: RemovalResult) async {
        let failed = Set(previous.failures.map(\.path))
        for i in items.indices { items[i].selected = failed.contains(items[i].url.path) }
        await remove(previous: previous)
    }

    func remove(previous: RemovalResult? = nil) async {
        guard let plan else { return }
        phase = .removing
        let chosen = selected
        do {
            var result = try await Task.detached { try await Remover.remove(plan, selected: chosen) }.value
            if let previous {
                result.removedCount += previous.removedCount
                result.removedBytes += previous.removedBytes
            }
            phase = .done(result)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

struct UninstallSheet: View {
    @ObservedObject var session: UninstallSession
    var onClose: (_ changedSomething: Bool) -> Void
    @State private var confirm = false

    private let bytes = ByteCountFormatter()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 680, idealWidth: 760, maxWidth: 900, minHeight: 420, idealHeight: 520, maxHeight: 700)
    }

    // MARK: Partes

    private var header: some View {
        HStack(spacing: 12) {
            if case .app(let app) = session.kind {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 40, height: 40)
            } else {
                Image(systemName: "sparkles").font(.system(size: 28)).foregroundStyle(.orange).frame(width: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).font(.title3).fontWeight(.semibold)
                Text("Revise o que será movido para o Lixo. Nada é apagado de vez.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .scanning:
            VStack(spacing: 12) {
                ProgressView()
                Text("Procurando arquivos em ~/Library, /Library, pastas temporárias, recibos de instalação…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .review:
            VStack(spacing: 0) {
                if !session.hasFullDiskAccess { fullDiskBanner }
                if session.items.isEmpty {
                    ContentUnavailableView("Nada encontrado", systemImage: "checkmark.seal",
                                           description: Text("Não há sobras para limpar."))
                        .frame(maxHeight: .infinity)
                } else {
                    itemList
                }
            }
        case .removing:
            VStack(spacing: 12) {
                ProgressView()
                Text("Fechando o app e movendo os itens para o Lixo…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done(let result):
            resultView(result)
        case .failed(let message):
            ContentUnavailableView("Não foi possível concluir", systemImage: "exclamationmark.triangle",
                                   description: Text(message))
                .frame(maxHeight: .infinity)
        }
    }

    private var fullDiskBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text("Sem Acesso Total ao Disco, o macOS esconde parte das pastas de outros apps e algumas sobras podem passar despercebidas.")
                .font(.callout)
            Spacer()
            Button("Liberar") { FullDiskAccess.openSettings() }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    private var itemList: some View {
        List {
            ForEach(session.groups, id: \.self) { group in
                Section {
                    ForEach($session.items) { $item in
                        if item.group == group { LeftoverRow(item: $item) }
                    }
                } header: {
                    HStack {
                        Text(group)
                        Spacer()
                        Button("Marcar todos") { session.setGroup(group, selected: true) }
                            .buttonStyle(.link).font(.caption)
                        Button("Nenhum") { session.setGroup(group, selected: false) }
                            .buttonStyle(.link).font(.caption)
                    }
                }
            }
            if let receipts = session.plan?.pkgReceipts, !receipts.isEmpty {
                Section("Recibos de instalação (.pkg) que serão esquecidos") {
                    ForEach(receipts, id: \.self) { Text($0).font(.caption.monospaced()) }
                }
            }
        }
        .listStyle(.inset)
    }

    private func resultView(_ r: RemovalResult) -> some View {
        VStack(spacing: 14) {
            Image(systemName: r.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(r.failures.isEmpty ? .green : .orange)
            Text("\(r.removedCount) itens (\(bytes.string(fromByteCount: r.removedBytes))) foram para o Lixo")
                .font(.title3)
            Text("Para liberar o espaço de vez, esvazie o Lixo. Se algo fizer falta, dá para recuperar de lá.")
                .foregroundStyle(.secondary)
            if r.needsFullDiskAccess {
                VStack(spacing: 8) {
                    Text("O macOS protege as pastas de dados dos apps. Para removê-las, libere o Atualizador em Ajustes › Privacidade e Segurança › Acesso Total ao Disco e toque em “Tentar de novo”.")
                        .multilineTextAlignment(.center).font(.callout)
                    HStack {
                        Button("Liberar acesso") { FullDiskAccess.openSettings() }
                        Button("Tentar de novo") { Task { await session.retryFailed(r) } }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.horizontal, 32)
            }
            if !r.failures.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Não foi possível mover:").fontWeight(.medium)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(r.failures, id: \.path) { f in
                                Text("\(f.path.abbreviatingHome) — \(f.reason)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxHeight: 160)
                }
                .padding(.horizontal, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack {
            if case .review = session.phase, !session.items.isEmpty {
                Text("\(session.selected.count) de \(session.items.count) itens · \(bytes.string(fromByteCount: session.selectedBytes))")
                    .foregroundStyle(.secondary)
                if session.needsAdmin {
                    Label("pede senha de administrador", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                }
                if session.protectedSelectedCount > 0 {
                    Label("\(session.protectedSelectedCount) precisam de Acesso Total ao Disco", systemImage: "exclamationmark.shield")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            switch session.phase {
            case .done, .failed:
                Button("Fechar") { onClose(true) }.keyboardShortcut(.defaultAction)
            case .review:
                Button("Cancelar") { onClose(false) }.keyboardShortcut(.cancelAction)
                Button(role: .destructive) { confirm = true } label: {
                    Text("Mover para o Lixo")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(session.selected.isEmpty)
            default:
                Button("Cancelar") { onClose(false) }.disabled(true)
            }
        }
        .padding(16)
        .confirmationDialog(confirmTitle, isPresented: $confirm) {
            Button("Mover para o Lixo", role: .destructive) { Task { await session.remove() } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    private var confirmTitle: String {
        "Mover \(session.selected.count) itens (\(bytes.string(fromByteCount: session.selectedBytes))) para o Lixo?"
    }

    private var confirmMessage: String {
        var m = "Eles ficam no Lixo até você esvaziá-lo."
        if case .app(let app) = session.kind {
            m = "\(app.name) será fechado se estiver aberto. " + m
        }
        return m
    }
}

struct LeftoverRow: View {
    @Binding var item: Leftover
    private static let bytes = ByteCountFormatter()

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: $item.selected).labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.path.abbreviatingHome)
                    .lineLimit(1).truncationMode(.middle)
                    .help(item.url.path)
                HStack(spacing: 6) {
                    Text(item.reason)
                    if item.isSystem { Label("sistema", systemImage: "lock").labelStyle(.titleAndIcon) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(item.size.map { Self.bytes.string(fromByteCount: $0) } ?? "—")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless)
                .help("Mostrar no Finder")
        }
    }
}

extension String {
    var abbreviatingHome: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return hasPrefix(home) ? "~" + dropFirst(home.count) : self
    }
}
