import Foundation

struct RemovalResult: Sendable {
    var removedCount = 0
    var removedBytes: Int64 = 0
    /// Itens que continuaram no lugar (caminho, motivo)
    var failures: [(path: String, reason: String)] = []
    var forgottenReceipts: [String] = []
    /// Alguma falha foi por falta de Acesso Total ao Disco
    var needsFullDiskAccess = false
}

/// Remove os itens escolhidos: fecha o app, desliga serviços e manda tudo para o Lixo.
enum Remover {
    static func remove(_ plan: UninstallPlan, selected: [Leftover]) async throws -> RemovalResult {
        let fm = FileManager.default
        var result = RemovalResult()

        // 1. Fecha o app e seus helpers (força, se não fecharem)
        if let app = plan.app {
            let running = AppQuitter.running(bundleIDs: plan.bundleIDs, inside: app.url)
            try await AppQuitter.quit(running, force: true, timeout: 12)
        }

        // 2. Desliga serviços do usuário antes de remover o arquivo deles
        let uid = getuid()
        for item in selected where item.isLaunchd && !item.isSystem {
            _ = try? Shell.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(item.launchdLabel!)"])
        }

        // 3. Lixo (sem senha) para o que for do usuário
        var needsAdmin: [Leftover] = []
        for item in selected {
            guard fm.fileExists(atPath: item.url.path) else { continue }
            if item.onlyIfEmpty, !isEmptyDir(item.url) { continue }
            if item.isSystem { needsAdmin.append(item); continue }
            do {
                try fm.trashItem(at: item.url, resultingItemURL: nil)
            } catch {
                // Pastas protegidas: nem o administrador consegue sem Acesso Total ao Disco
                if item.isProtectedByMacOS {
                    result.failures.append((item.url.path, "Protegido pelo macOS: libere o Acesso Total ao Disco"))
                    result.needsFullDiskAccess = true
                } else {
                    needsAdmin.append(item)
                }
            }
        }

        // 4. Itens do sistema e recibos .pkg: uma única senha de administrador
        if !needsAdmin.isEmpty || !plan.pkgReceipts.isEmpty {
            let q = AdminRunner.quote
            let trash = fm.urls(for: .trashDirectory, in: .userDomainMask).first?.path
                ?? SearchLocations.home.appendingPathComponent(".Trash").path
            var lines: [String] = []
            for item in needsAdmin {
                if let label = item.launchdLabel {
                    let domain = item.url.path.hasPrefix("/Library/LaunchDaemons") ? "system" : "gui/\(uid)"
                    lines.append("/bin/launchctl bootout \(domain)/\(q(label)) >/dev/null 2>&1")
                }
                let dest = "\(trash)/\(item.url.lastPathComponent) \(UUID().uuidString.prefix(6))"
                lines.append("if [ -e \(q(item.url.path)) ]; then /bin/mv \(q(item.url.path)) \(q(dest)) && /usr/sbin/chown -R \(uid) \(q(dest)); fi")
            }
            for id in plan.pkgReceipts {
                lines.append("/usr/sbin/pkgutil --forget \(q(id)) >/dev/null 2>&1")
            }
            // cada linha roda mesmo se a anterior falhar
            let script = lines.map { "( \($0) ) || true" }.joined(separator: "; ")
            do {
                try await AdminRunner.run(script)
                result.forgottenReceipts = plan.pkgReceipts
            } catch {
                for item in needsAdmin where fm.fileExists(atPath: item.url.path) {
                    result.failures.append((item.url.path, error.localizedDescription))
                }
            }
        }

        // 5. Confere o que realmente saiu do lugar
        for item in selected {
            if fm.fileExists(atPath: item.url.path) {
                if item.onlyIfEmpty && !isEmptyDir(item.url) { continue }
                if !result.failures.contains(where: { $0.path == item.url.path }) {
                    if item.isProtectedByMacOS && !FullDiskAccess.isGranted {
                        result.failures.append((item.url.path, "Protegido pelo macOS: libere o Acesso Total ao Disco"))
                        result.needsFullDiskAccess = true
                    } else {
                        result.failures.append((item.url.path, "Não foi possível mover (sem permissão ou em uso)"))
                    }
                }
            } else {
                result.removedCount += 1
                result.removedBytes += item.size ?? 0
            }
        }
        return result
    }

    private static func isEmptyDir(_ url: URL) -> Bool {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return items.allSatisfy { $0 == ".DS_Store" || $0 == ".localized" }
    }
}
