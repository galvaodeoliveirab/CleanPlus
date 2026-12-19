import Foundation

/// Ponto de entrada: abre a interface, ou roda em modo terminal:
///   --cli                 lista os apps e o status de atualização
///   --verify "Nome"       baixa e verifica a atualização, sem instalar
///   --install "Nome"      baixa, verifica e instala
///   --receita "Nome"      mostra os dados para criar uma receita
///   --simular-desinstalar "Nome"   lista o que seria removido (não apaga nada)
///   --sobras              lista sobras de apps já removidos (não apaga nada)
@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--cli") {
            runAsync { await report() }
        } else if let i = args.firstIndex(of: "--simular-desinstalar"), i + 1 < args.count {
            runAsync {
                let all = AppScanner.scan()
                guard let app = all.first(where: { $0.name.caseInsensitiveCompare(args[i + 1]) == .orderedSame })
                else { print("App não encontrado"); return 1 }
                printPlan(await LeftoverScanner.plan(for: app, installed: all))
                return 0
            }
        } else if let i = args.firstIndex(of: "--desinstalar"), i + 1 < args.count {
            // move para o Lixo os itens marcados, igual ao botão da interface
            runAsync {
                let all = AppScanner.scan()
                guard let app = all.first(where: { $0.name.caseInsensitiveCompare(args[i + 1]) == .orderedSame })
                else { print("App não encontrado"); return 1 }
                let plan = await LeftoverScanner.plan(for: app, installed: all)
                do {
                    let r = try await Remover.remove(plan, selected: plan.items.filter(\.selected))
                    print("Movidos para o Lixo: \(r.removedCount) itens")
                    r.failures.forEach { print("  FALHOU: \($0.path) — \($0.reason)") }
                    return r.failures.isEmpty ? 0 : 2
                } catch { print("ERRO: \(error.localizedDescription)"); return 2 }
            }
        } else if args.contains("--diagnostico") {
            // só lê: mostra o que o painel, a limpeza e os arquivos grandes encontrariam
            runAsync {
                let m = SystemStats.machine()
                print("\(m.name) · \(m.chip) · \(m.cores) núcleos · \(m.osVersion)")
                if let d = SystemStats.disk() {
                    print("Disco: \(Bytes.format(d.free)) livres de \(Bytes.format(d.total)) (+\(Bytes.format(d.purgeable)) purgáveis)")
                }
                if let mem = SystemStats.memory() {
                    print("Memória: \(Bytes.format(mem.used)) de \(Bytes.format(mem.total)) · apps \(Bytes.format(mem.app)) · fixa \(Bytes.format(mem.wired)) · comprimida \(Bytes.format(mem.compressed)) · pressão \(mem.pressure)")
                }
                if let b = SystemStats.battery() {
                    print("Bateria: \(b.percent)% · saúde \(b.health.map { "\(Int($0 * 100))%" } ?? "?") · ciclos \(b.cycleCount.map(String.init) ?? "?")")
                }
                print("Lixo: \(SystemStats.trashSize().map(Bytes.format) ?? "sem acesso")")
                print("\n== Limpeza")
                for c in await JunkScanner.scan() {
                    print("\(c.title): \(Bytes.format(c.selectedBytes)) marcados de \(Bytes.format(c.totalBytes)) (\(c.items.count) itens)")
                    for i in c.items.prefix(4) { print("   \(i.selected ? "[x]" : "[ ]") \(i.name) — \(Bytes.format(i.size)) · \(i.detail)") }
                }
                print("\n== Arquivos grandes (> 100 MB)")
                let files = await LargeFileScanner.scan(minBytes: 100_000_000)
                for f in files.prefix(15) {
                    print("   \(Bytes.format(f.size).padding(toLength: 9, withPad: " ", startingAt: 0)) \(f.url.path.abbreviatingHome) — \(f.advice.text)")
                }
                print("   total: \(files.count) arquivos")
                print("\n== Inicialização")
                for s in StartupScanner.scan() {
                    print("   \(s.ownerName) [\(s.label)] \(s.scope.rawValue)\(s.isLoaded ? " · rodando" : "")\(s.isBroken ? " · PROGRAMA NÃO EXISTE" : "")")
                }
                return 0
            }
        } else if args.contains("--sobras") {
            runAsync { printPlan(await LeftoverScanner.orphanPlan()); return 0 }
        } else if let i = args.firstIndex(of: "--receita"), i + 1 < args.count {
            runAsync {
                guard let app = AppScanner.scan().first(where: { $0.name.caseInsensitiveCompare(args[i + 1]) == .orderedSame })
                else { print("App não encontrado"); return 1 }
                print(RecipeHelper.report(for: app, status: await UpdateChecker.check(app)))
                return 0
            }
        } else if let i = args.firstIndex(where: { $0 == "--verify" || $0 == "--install" }), i + 1 < args.count {
            runAsync { await install(named: args[i + 1], dryRun: args[i] == "--verify") }
        } else {
            CleanPlusApp.main()
        }
    }

    private static func runAsync(_ work: @escaping @Sendable () async -> Int32) {
        Task { exit(await work()) }
        dispatchMain()
    }

    private static func printPlan(_ plan: UninstallPlan) {
        let home = SearchLocations.home.path
        let fmt = ByteCountFormatter()
        var group = ""
        for item in plan.items {
            if item.group != group { group = item.group; print("\n== \(group)") }
            let mark = item.selected ? "[x]" : "[ ]"
            let size = item.size.map { fmt.string(fromByteCount: $0) } ?? "?"
            print("\(mark) \(item.url.path.replacingOccurrences(of: home, with: "~"))  (\(size))  — \(item.reason)")
        }
        if !plan.pkgReceipts.isEmpty { print("\nRecibos .pkg: \(plan.pkgReceipts.joined(separator: ", "))") }
        let total = plan.items.filter(\.selected).compactMap(\.size).reduce(0, +)
        print("\nMarcados: \(plan.items.filter(\.selected).count) de \(plan.items.count) itens, \(fmt.string(fromByteCount: total))")
        print("Acesso Total ao Disco: \(FullDiskAccess.isGranted ? "sim" : "NÃO (algumas pastas podem ficar invisíveis)")")
    }

    private static func report() async -> Int32 {
        let apps = AppScanner.scan().filter { $0.bundleID != AppScanner.ownBundleID }
        await withTaskGroup(of: String.self) { group in
            for app in apps {
                group.addTask {
                    let status = await UpdateChecker.check(app)
                    let result: String
                    switch status {
                    case .updateAvailable(let v): result = "ATUALIZAR → \(v.version) [\(v.source.rawValue)]"
                    case .upToDate(let v) where v.isOlder: result = "em dia (instalada é mais nova que \(v.source.rawValue) \(v.version))"
                    case .upToDate(let v): result = "em dia (\(v.version)) [\(v.source.rawValue)]"
                    case .local(let n): result = "local: \(n)"
                    case .unknown(let r): result = "? \(r)"
                    case .managed(let n): result = "auto: \(n)"
                    default: result = "-"
                    }
                    return "\(app.name.padding(toLength: 24, withPad: " ", startingAt: 0)) \(app.displayVersion.padding(toLength: 16, withPad: " ", startingAt: 0)) \(result)"
                }
            }
            var lines: [String] = []
            for await line in group { lines.append(line) }
            lines.sorted().forEach { print($0) }
        }
        return 0
    }

    private static func install(named name: String, dryRun: Bool) async -> Int32 {
        guard let app = AppScanner.scan().first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            print("App não encontrado: \(name)"); return 1
        }
        guard case .updateAvailable(let v) = await UpdateChecker.check(app) else {
            print("\(app.name): sem atualização disponível"); return 0
        }
        print("\(app.name) \(app.displayVersion) → \(v.version) [\(v.source.rawValue)]")
        print("  download: \(v.downloadURL?.absoluteString ?? "-")")
        print("  sha256: \(v.sha256 ?? "-")  edSignature: \(v.edSignature != nil ? "sim" : "-")  chave Sparkle no app: \(app.sparklePublicKey != nil ? "sim" : "-")")

        let installer = Installer(app: app, version: v, dryRun: dryRun) { phase in
            switch phase {
            case .downloading: break
            case .verifying: print("  verificando…")
            case .installing: print("  instalando…")
            }
        }
        do {
            let outcome = try await installer.run()
            print("  resultado: \(outcome)")
            return 0
        } catch {
            print("  ERRO: \(error.localizedDescription)")
            return 2
        }
    }
}
