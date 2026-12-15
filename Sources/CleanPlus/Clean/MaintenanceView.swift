import AppKit
import Darwin
import SwiftUI

/// Tarefas de manutenção do macOS. As que precisam de administrador rodam juntas, com uma senha só.
enum MaintenanceTask: String, CaseIterable, Identifiable, Sendable {
    case purgeMemory, flushDNS, rebuildLaunchServices, thinSnapshots, reindexSpotlight
    var id: String { rawValue }

    var title: String {
        switch self {
        case .purgeMemory: return "Liberar memória"
        case .flushDNS: return "Limpar cache de DNS"
        case .rebuildLaunchServices: return "Refazer o menu “Abrir com”"
        case .thinSnapshots: return "Apagar snapshots locais do Time Machine"
        case .reindexSpotlight: return "Reindexar o Spotlight"
        }
    }

    var icon: String {
        switch self {
        case .purgeMemory: return "memorychip"
        case .flushDNS: return "network"
        case .rebuildLaunchServices: return "list.bullet.rectangle"
        case .thinSnapshots: return "clock.arrow.circlepath"
        case .reindexSpotlight: return "magnifyingglass"
        }
    }

    var explanation: String {
        switch self {
        case .purgeMemory:
            return "Esvazia a memória de arquivos em cache. Ajuda quando o Mac ficou lento depois de usar apps pesados; os apps abertos continuam como estão."
        case .flushDNS:
            return "Resolve sites que não abrem ou que abrem a versão antiga depois de uma mudança de rede ou de DNS."
        case .rebuildLaunchServices:
            return "Remove apps duplicados ou já apagados do menu “Abrir com” do Finder."
        case .thinSnapshots:
            return "O macOS guarda cópias locais do Time Machine que ocupam espaço. Os backups no disco externo não são tocados."
        case .reindexSpotlight:
            return "Use quando a busca não encontra arquivos que existem. O Spotlight fica lento por algum tempo enquanto refaz o índice."
        }
    }

    var needsAdmin: Bool { self != .rebuildLaunchServices }

    var command: String {
        switch self {
        case .purgeMemory: return "/usr/sbin/purge"
        case .flushDNS: return "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder"
        case .rebuildLaunchServices:
            return "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -kill -r -domain local -domain system -domain user"
        case .thinSnapshots: return "/usr/bin/tmutil deletelocalsnapshots /"
        case .reindexSpotlight: return "/usr/bin/mdutil -E /"
        }
    }
}

/// Um app aberto e quanto de memória ele usa
struct HeavyApp: Identifiable {
    let id: pid_t
    let app: NSRunningApplication
    let memory: Int64
}

@MainActor
final class MaintenanceModel: ObservableObject {
    @Published var selected: Set<MaintenanceTask> = [.flushDNS, .rebuildLaunchServices]
    @Published var running = false
    @Published var lastRun: [MaintenanceTask: Bool] = [:]
    @Published var message: String?
    @Published var snapshotCount: Int?
    @Published var heavyApps: [HeavyApp] = []
    private var timer: Timer?

    func start() {
        refreshApps()
        countSnapshots()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                // minimizada ou escondida: não mede nada
                guard NSApp.windows.contains(where: { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) })
                else { return }
                self?.refreshApps()
            }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func countSnapshots() {
        Task {
            let out = await Task.detached { try? Shell.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]) }.value
            snapshotCount = out?.split(separator: "\n").filter { $0.contains("com.apple.TimeMachine") }.count
        }
    }

    func run() async {
        let tasks = MaintenanceTask.allCases.filter(selected.contains)
        guard !tasks.isEmpty else { return }
        running = true
        message = nil
        defer { running = false }

        // Tarefas sem senha
        for t in tasks where !t.needsAdmin {
            let ok = await Task.detached { (try? Shell.run("/bin/sh", ["-c", t.command])) != nil }.value
            lastRun[t] = ok
        }
        // Tarefas de administrador: uma senha para todas
        let admin = tasks.filter(\.needsAdmin)
        if !admin.isEmpty {
            let script = admin.map { "( \($0.command) ) >/dev/null 2>&1 || true" }.joined(separator: "; ")
            do {
                try await AdminRunner.run(script)
                admin.forEach { lastRun[$0] = true }
            } catch {
                admin.forEach { lastRun[$0] = false }
                message = error.localizedDescription
            }
        }
        if tasks.contains(.thinSnapshots) { countSnapshots() }
    }

    func refreshApps() {
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
        let bundles = apps.compactMap { a in a.bundleURL.map { ($0.path + "/", a.processIdentifier) } }

        // Soma os processos auxiliares (navegadores e apps Electron têm dezenas) ao app dono
        var totals: [pid_t: Int64] = [:]
        for pid in Self.allPIDs() {
            guard let path = Self.path(of: pid),
                  let owner = bundles.filter({ path.hasPrefix($0.0) }).max(by: { $0.0.count < $1.0.count }) else { continue }
            totals[owner.1, default: 0] += Self.footprint(pid)
        }
        heavyApps = apps
            .map { HeavyApp(id: $0.processIdentifier, app: $0, memory: totals[$0.processIdentifier] ?? Self.footprint($0.processIdentifier)) }
            .filter { $0.memory > 0 }
            .sorted { $0.memory > $1.memory }
            .prefix(8)
            .map { $0 }
    }

    private static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(Int(max(n, 0)))).filter { $0 > 0 }
    }

    private static func path(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
    }

    /// Memória do processo como o Monitor de Atividade mostra ("Memória")
    private static func footprint(_ pid: pid_t) -> Int64 {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return r == 0 ? Int64(info.ri_phys_footprint) : 0
    }

    func quit(_ app: HeavyApp) {
        app.app.terminate()
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            refreshApps()
        }
    }
}

struct MaintenanceView: View {
    @EnvironmentObject var model: MaintenanceModel
    @EnvironmentObject var dashboard: DashboardModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                tasks
                heavy
            }
            .padding(24)
        }
        .navigationTitle("Manutenção")
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private var tasks: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tarefas").font(.title3.weight(.semibold))
            VStack(spacing: 0) {
                ForEach(MaintenanceTask.allCases) { t in
                    HStack(alignment: .top, spacing: 12) {
                        Toggle("", isOn: Binding(
                            get: { model.selected.contains(t) },
                            set: { if $0 { model.selected.insert(t) } else { model.selected.remove(t) } }))
                            .labelsHidden().toggleStyle(.checkbox)
                        Image(systemName: t.icon).foregroundStyle(Color.accentColor).frame(width: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(t.title).fontWeight(.medium)
                                if t == .thinSnapshots, let n = model.snapshotCount {
                                    Text(n == 0 ? "nenhum agora" : "\(n) no disco")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if let ok = model.lastRun[t] {
                                    Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .foregroundStyle(ok ? .green : .red)
                                }
                            }
                            Text(t.explanation).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if t.needsAdmin { Image(systemName: "lock").foregroundStyle(.tertiary).help("Pede senha de administrador") }
                    }
                    .padding(12)
                    if t != MaintenanceTask.allCases.last { Divider() }
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))

            HStack {
                if let m = model.message { Text(m).foregroundStyle(.red).font(.callout) }
                Spacer()
                if model.running { ProgressView().controlSize(.small) }
                Button("Executar \(model.selected.count) tarefa(s)") { Task { await model.run() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.selected.isEmpty || model.running)
            }
        }
    }

    private var heavy: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Apps abertos que mais usam memória").font(.title3.weight(.semibold))
                Spacer()
                if let m = dashboard.memory {
                    Text("\(Bytes.format(m.used)) de \(Bytes.format(m.total)) em uso").foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 0) {
                ForEach(model.heavyApps) { h in
                    HStack(spacing: 12) {
                        if let icon = h.app.icon { Image(nsImage: icon).resizable().frame(width: 28, height: 28) }
                        Text(h.app.localizedName ?? "App").fontWeight(.medium)
                        Spacer()
                        Text(Bytes.format(h.memory)).monospacedDigit().foregroundStyle(.secondary)
                        Button("Fechar") { model.quit(h) }.controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    if h.id != model.heavyApps.last?.id { Divider() }
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))
            Text("“Fechar” pede ao app para sair normalmente, como no menu dele: o app pode perguntar se você quer salvar.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
