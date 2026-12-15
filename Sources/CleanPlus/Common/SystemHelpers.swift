import AppKit
import Foundation

/// Fecha apps em execução e confirma pelo PID que fecharam.
enum AppQuitter {
    /// Instâncias rodando de qualquer um dos bundle IDs (opcionalmente só as que estão dentro de `inside`)
    static func running(bundleIDs: Set<String>, inside path: URL? = nil) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            if let id = app.bundleIdentifier, bundleIDs.contains(id) || bundleIDs.contains(id.lowercased()) { return true }
            if let path, let url = app.bundleURL?.standardizedFileURL.path {
                return url.hasPrefix(path.standardizedFileURL.path + "/") || url == path.standardizedFileURL.path
            }
            return false
        }
    }

    /// Pede para fechar; se `force`, força o encerramento após o tempo limite.
    /// Retorna se havia algo rodando.
    @discardableResult
    static func quit(_ apps: [NSRunningApplication], force: Bool = false, timeout: Double = 20) async throws -> Bool {
        guard !apps.isEmpty else { return false }
        // Confere pelo PID: `isTerminated` só atualiza com o run loop principal rodando
        let pids = apps.map(\.processIdentifier)
        func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

        apps.forEach { $0.terminate() }
        let steps = Int(timeout * 4)
        for i in 0..<steps {
            if !pids.contains(where: alive) { return true }
            if force && i == steps / 2 { apps.forEach { $0.forceTerminate() } }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        if !pids.contains(where: alive) { return true }
        throw InstallError.appStillRunning
    }
}

/// Executa um script de shell como administrador (o macOS pede a senha numa janela própria).
enum AdminRunner {
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func run(_ script: String) async throws {
        let escaped = script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with administrator privileges"

        let errorMessage: String? = await MainActor.run {
            var err: NSDictionary?
            guard let script = NSAppleScript(source: source) else { return "Não foi possível pedir a senha de administrador" }
            script.executeAndReturnError(&err)
            guard let err else { return nil }
            return (err[NSAppleScript.errorMessage] as? String) ?? "Erro ao executar como administrador (\(err))"
        }
        if let errorMessage {
            if errorMessage.contains("canceled") || errorMessage.contains("cancelad") {
                throw InstallError.commandFailed("Operação cancelada.")
            }
            if errorMessage.contains("not permitted") || errorMessage.contains("Permission denied") {
                throw InstallError.permissionDenied
            }
            throw InstallError.commandFailed(errorMessage)
        }
    }
}

/// Acesso Total ao Disco: sem ele o macOS esconde parte das pastas de outros apps.
enum FullDiskAccess {
    static var isGranted: Bool {
        // Só dá para abrir este arquivo com Acesso Total ao Disco
        let probe = "/Library/Application Support/com.apple.TCC/TCC.db"
        if let h = FileHandle(forReadingAtPath: probe) { try? h.close(); return true }
        return false
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
