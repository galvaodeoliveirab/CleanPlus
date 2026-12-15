import AppKit
import SwiftUI

/// Leituras ao vivo do Mac para o painel
@MainActor
final class DashboardModel: ObservableObject {
    @Published var disk: SystemStats.Disk?
    @Published var memory: SystemStats.Memory?
    @Published var cpu: Double = 0
    @Published var cpuHistory: [Double] = []
    @Published var battery: SystemStats.Battery?
    @Published var trashBytes: Int64?
    @Published var isEmptyingTrash = false
    @Published var uptime: TimeInterval = 0
    let machine = SystemStats.machine()

    private var lastTicks = SystemStats.cpuTicks()
    private var timer: Timer?
    private var tick = 0

    func start() {
        guard timer == nil else { return }
        refreshSlow()
        refreshFast()
        refreshTrash()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.windowIsOnScreen else { return }
                self.refreshFast()
                self.tick += 1
                if self.tick % 5 == 0 { self.refreshSlow() }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func refreshFast() {
        memory = SystemStats.memory()
        if let now = SystemStats.cpuTicks() {
            if let lastTicks { cpu = now.usage(since: lastTicks) }
            lastTicks = now
            cpuHistory.append(cpu)
            if cpuHistory.count > 60 { cpuHistory.removeFirst(cpuHistory.count - 60) }
        }
    }

    /// Só atualiza com a janela visível: minimizada ou escondida, o painel não gasta nada
    private static var windowIsOnScreen: Bool {
        NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) }
    }

    func refreshSlow() {
        disk = SystemStats.disk()
        battery = SystemStats.battery()
        uptime = SystemStats.uptime
    }

    /// Medir o Lixo percorre todos os arquivos dele: só ao abrir o painel e depois de limpar,
    /// nunca no relógio, e uma medição por vez
    private var measuringTrash = false
    func refreshTrash() {
        guard !measuringTrash else { return }
        measuringTrash = true
        Task {
            let size = await Task.detached(priority: .utility) { SystemStats.trashSize() }.value
            self.trashBytes = size
            self.measuringTrash = false
        }
    }

    func emptyTrash() async {
        isEmptyingTrash = true
        defer { isEmptyingTrash = false }
        do {
            try await SystemStats.emptyTrash()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Não foi possível esvaziar o Lixo"
            alert.informativeText = "\(error.localizedDescription)\n\nSe o macOS pediu permissão para controlar o Finder, libere em Ajustes › Privacidade e Segurança › Automação."
            alert.runModal()
        }
        refreshSlow()
        refreshTrash()
    }
}

struct DashboardView: View {
    @EnvironmentObject var dashboard: DashboardModel
    @EnvironmentObject var updates: UpdatesModel
    @EnvironmentObject var junk: JunkModel
    @Binding var selection: SidebarItem?
    @State private var confirmTrash = false

    private let columns = [GridItem(.adaptive(minimum: 260), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                LazyVGrid(columns: columns, spacing: 16) {
                    diskCard
                    memoryCard
                    cpuCard
                    if let b = dashboard.battery { batteryCard(b) }
                    updatesCard
                    junkCard
                    trashCard
                }
            }
            .padding(24)
        }
        .navigationTitle("Visão geral")
        .onAppear { dashboard.start() }
        .onDisappear { dashboard.stop() }
        .confirmationDialog("Esvaziar o Lixo?", isPresented: $confirmTrash) {
            Button("Esvaziar Lixo", role: .destructive) { Task { await dashboard.emptyTrash() } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Os itens no Lixo serão apagados de vez e não poderão ser recuperados.")
        }
    }

    // MARK: Cabeçalho

    private var header: some View {
        let m = dashboard.machine
        return HStack(spacing: 16) {
            Image(systemName: "laptopcomputer")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(m.name).font(.title2).fontWeight(.semibold)
                Text("\(m.chip) · \(m.cores) núcleos · \(Bytes.format(m.memory)) de memória · \(m.osVersion)")
                    .foregroundStyle(.secondary)
                Text("Ligado há \(formatUptime(dashboard.uptime))")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
        }
    }

    // MARK: Cartões

    private var diskCard: some View {
        Card(title: "Armazenamento", icon: "internaldrive") {
            if let d = dashboard.disk {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Bytes.format(d.free)).font(.title.weight(.semibold)).monospacedDigit()
                        Text("livres de \(Bytes.format(d.total))").foregroundStyle(.secondary)
                    }
                    Meter(value: d.usedFraction, tint: d.usedFraction > 0.9 ? .red : d.usedFraction > 0.75 ? .orange : .accentColor)
                    if d.purgeable > 0 {
                        Text("+ \(Bytes.format(d.purgeable)) que o macOS libera sozinho quando precisa")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Não foi possível ler o disco").foregroundStyle(.secondary)
            }
        }
    }

    private var memoryCard: some View {
        Card(title: "Memória", icon: "memorychip") {
            if let m = dashboard.memory {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Bytes.format(m.used)).font(.title.weight(.semibold)).monospacedDigit()
                        Text("em uso de \(Bytes.format(m.total))").foregroundStyle(.secondary)
                    }
                    Meter(value: m.usedFraction, tint: pressureColor(m.pressure))
                    HStack(spacing: 10) {
                        legend("Apps", m.app)
                        legend("Fixa", m.wired)
                        legend("Comprimida", m.compressed)
                    }
                    HStack(spacing: 4) {
                        Circle().fill(pressureColor(m.pressure)).frame(width: 7, height: 7)
                        Text(pressureText(m.pressure))
                        if m.swapUsed > 0 { Text("· swap \(Bytes.format(m.swapUsed))") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var cpuCard: some View {
        Card(title: "Processador", icon: "cpu") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int((dashboard.cpu * 100).rounded()))%").font(.title.weight(.semibold)).monospacedDigit()
                    Text("em uso").foregroundStyle(.secondary)
                }
                Sparkline(values: dashboard.cpuHistory)
                    .frame(height: 34)
                Text(String(format: "Carga média (1 min): %.2f", SystemStats.loadAverage))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func batteryCard(_ b: SystemStats.Battery) -> some View {
        Card(title: "Bateria", icon: b.isCharging ? "battery.100.bolt" : "battery.75") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(b.percent)%").font(.title.weight(.semibold)).monospacedDigit()
                    Text(b.isCharging ? "carregando" : b.onAC ? "na tomada" : "na bateria").foregroundStyle(.secondary)
                }
                Meter(value: Double(b.percent) / 100, tint: b.percent <= 15 ? .red : .green)
                HStack(spacing: 10) {
                    if let h = b.health { Text("Saúde: \(Int((h * 100).rounded()))%") }
                    if let c = b.cycleCount { Text("\(c) ciclos") }
                    if let mins = b.minutesRemaining { Text("~\(mins / 60)h\(String(format: "%02d", mins % 60)) restantes") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var updatesCard: some View {
        Card(title: "Atualizações", icon: "arrow.down.circle") {
            VStack(alignment: .leading, spacing: 8) {
                if updates.isChecking {
                    HStack { ProgressView().controlSize(.small); Text("Verificando \(updates.progress.done) de \(updates.progress.total)…") }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(updates.updatesCount)").font(.title.weight(.semibold))
                        Text(updates.updatesCount == 1 ? "app para atualizar" : "apps para atualizar").foregroundStyle(.secondary)
                    }
                }
                Text("\(updates.entries.count) apps instalados").font(.caption).foregroundStyle(.secondary)
                Button(updates.updatesCount > 0 ? "Ver atualizações" : "Ver apps") { selection = .updates }
            }
        }
    }

    private var junkCard: some View {
        Card(title: "Limpeza", icon: "sparkles") {
            VStack(alignment: .leading, spacing: 8) {
                switch junk.phase {
                case .idle:
                    Text("Caches, logs e arquivos temporários que dá para remover com segurança.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Analisar agora") { selection = .cleanup; junk.scan() }
                case .scanning:
                    HStack { ProgressView().controlSize(.small); Text("Analisando…") }
                default:
                    HStack(alignment: .firstTextBaseline) {
                        Text(Bytes.format(junk.totalBytes)).font(.title.weight(.semibold)).monospacedDigit()
                        Text("para limpar").foregroundStyle(.secondary)
                    }
                    Button("Revisar") { selection = .cleanup }
                }
            }
        }
    }

    private var trashCard: some View {
        Card(title: "Lixo", icon: "trash") {
            VStack(alignment: .leading, spacing: 8) {
                if let t = dashboard.trashBytes {
                    HStack(alignment: .firstTextBaseline) {
                        Text(Bytes.format(t)).font(.title.weight(.semibold)).monospacedDigit()
                        Text("no Lixo").foregroundStyle(.secondary)
                    }
                    Button(dashboard.isEmptyingTrash ? "Esvaziando…" : "Esvaziar Lixo") { confirmTrash = true }
                        .disabled(t == 0 || dashboard.isEmptyingTrash)
                } else {
                    Text("Libere o Acesso Total ao Disco para ver o tamanho do Lixo.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Liberar acesso") { FullDiskAccess.openSettings() }
                }
            }
        }
    }

    // MARK: Ajudantes

    private func legend(_ name: String, _ bytes: Int64) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.caption2).foregroundStyle(.tertiary)
            Text(Bytes.format(bytes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func pressureColor(_ p: SystemStats.Pressure) -> Color {
        switch p { case .normal: return .green; case .warning: return .orange; case .critical: return .red }
    }

    private func pressureText(_ p: SystemStats.Pressure) -> String {
        switch p {
        case .normal: return "Pressão de memória normal"
        case .warning: return "Memória apertada: feche apps que não está usando"
        case .critical: return "Memória crítica"
        }
    }

    private func formatUptime(_ t: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = t >= 86_400 ? [.day, .hour] : [.hour, .minute]
        f.unitsStyle = .full
        f.calendar?.locale = Locale(identifier: "pt_BR")
        return f.string(from: t) ?? "-"
    }
}

// MARK: - Componentes

enum Bytes {
    private static let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()
    static func format(_ n: Int64) -> String { formatter.string(fromByteCount: n) }
}

struct Card<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(.secondary)
            content
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))
    }
}

struct Meter: View {
    let value: Double
    var tint: Color = .accentColor

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint.gradient)
                    .frame(width: max(g.size.width * min(max(value, 0), 1), 6))
            }
        }
        .frame(height: 8)
        .animation(.easeOut(duration: 0.4), value: value)
    }
}

struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { g in
            let pts = points(in: g.size)
            ZStack {
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: CGPoint(x: first.x, y: g.size.height))
                    pts.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: pts.last!.x, y: g.size.height))
                }
                .fill(Color.accentColor.opacity(0.15))
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    pts.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(Color.accentColor, lineWidth: 1.5)
            }
        }
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let step = size.width / CGFloat(59)
        let offset = CGFloat(60 - values.count) * step
        return values.enumerated().map { i, v in
            CGPoint(x: offset + CGFloat(i) * step, y: size.height * (1 - CGFloat(v)))
        }
    }
}
