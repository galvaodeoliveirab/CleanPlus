import AppKit
import Foundation

enum InstallError: LocalizedError {
    case noDownloadURL
    case downloadFailed(String)
    case checksumMismatch
    case signatureInvalid(String)
    case teamMismatch(expected: String, got: String)
    case appNotFoundInArchive
    case appStillRunning
    case permissionDenied
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .noDownloadURL: return "Não há link de download para este app."
        case .downloadFailed(let m): return "O download falhou: \(m)"
        case .checksumMismatch: return "O arquivo baixado não confere com o código de verificação publicado. Instalação cancelada."
        case .signatureInvalid(let m): return "Verificação de segurança falhou: \(m)."
        case .teamMismatch(let e, let g):
            return "O app baixado é de outro desenvolvedor (esperado \(e), veio \(g)). Instalação cancelada."
        case .appNotFoundInArchive: return "Não encontrei o app dentro do arquivo baixado."
        case .appStillRunning: return "O app continua aberto. Feche-o e tente de novo."
        case .permissionDenied:
            return "O macOS bloqueou a troca do app. Libere o Atualizador em Ajustes do Sistema › Privacidade e Segurança › Gerenciamento de Apps."
        case .commandFailed(let m): return m
        }
    }
}

enum InstallPhase: Sendable {
    case downloading(Double)
    case verifying
    case installing
}

enum InstallOutcome: Sendable {
    /// App substituído (e reaberto, se estava aberto)
    case installed
    /// Era um .pkg: o Instalador do macOS foi aberto para concluir
    case openedPackage
    /// Modo de teste: tudo verificado, nada foi trocado
    case verifiedOnly
}

/// Baixa, verifica e instala a nova versão de um app.
struct Installer {
    let app: InstalledApp
    let version: AvailableVersion
    var dryRun = false
    var onPhase: @Sendable (InstallPhase) -> Void = { _ in }

    private var fm: FileManager { .default }

    func run() async throws -> InstallOutcome {
        guard let url = version.downloadURL else { throw InstallError.noDownloadURL }

        let work = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Atualizador/downloads/\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        var mountPoint: URL?
        var keepWorkDir = false
        defer {
            if let mountPoint { _ = try? Shell.run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"]) }
            if !keepWorkDir { try? fm.removeItem(at: work) }
        }

        // 1. Download
        onPhase(.downloading(0))
        let file = try await Downloader.download(url, into: work) { p in onPhase(.downloading(p)) }

        // 2. Integridade do arquivo
        onPhase(.verifying)
        if let sha = version.sha256 {
            try Verifier.checkSHA256(of: file, expected: sha)
        }
        if let sha = version.sha512 {
            try Verifier.checkSHA512(of: file, expectedBase64: sha)
        }
        if let sig = version.edSignature, let key = app.sparklePublicKey {
            try Verifier.checkEdSignature(of: file, signature: sig, publicKey: key)
        }

        // 3. Extrair
        let extracted = work.appendingPathComponent("conteudo", isDirectory: true)
        try fm.createDirectory(at: extracted, withIntermediateDirectories: true)
        var searchRoot = extracted

        switch Self.format(of: file) {
        case .pkg:
            return try openPackage(file, keepingWorkDir: &keepWorkDir)
        case .zip:
            try Shell.run("/usr/bin/ditto", ["-x", "-k", file.path, extracted.path])
        case .tar:
            try Shell.run("/usr/bin/tar", ["-xf", file.path, "-C", extracted.path])
        case .dmg:
            let mnt = work.appendingPathComponent("volume", isDirectory: true)
            try fm.createDirectory(at: mnt, withIntermediateDirectories: true)
            // "Y" aceita automaticamente DMGs com tela de licença
            try Shell.run("/usr/bin/hdiutil",
                          ["attach", file.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mnt.path],
                          input: "Y\n")
            mountPoint = mnt
            searchRoot = mnt
        }

        // 4. Encontrar o .app certo (mesmo bundle ID)
        guard let newApp = findApp(in: searchRoot) else {
            if let pkg = findFile(in: searchRoot, extensions: ["pkg", "mpkg"]) {
                let copy = work.appendingPathComponent(pkg.lastPathComponent)
                try fm.copyItem(at: pkg, to: copy)
                return try openPackage(copy, keepingWorkDir: &keepWorkDir)
            }
            throw InstallError.appNotFoundInArchive
        }

        // 5. Assinatura de código: íntegra e do mesmo desenvolvedor
        try Verifier.checkSameDeveloper(installed: app.url, candidate: newApp)
        if dryRun { return .verifiedOnly }

        // 6. Fechar o app, trocar e reabrir
        onPhase(.installing)
        let wasRunning = try await quitRunningInstances()
        try await replace(with: newApp)
        if wasRunning {
            _ = try? await NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
        }
        return .installed
    }

    // MARK: - Formatos

    private enum Format { case zip, dmg, pkg, tar }

    private static func format(of file: URL) -> Format {
        let name = file.lastPathComponent.lowercased()
        if name.hasSuffix(".zip") { return .zip }
        if name.hasSuffix(".pkg") || name.hasSuffix(".mpkg") { return .pkg }
        if name.hasSuffix(".dmg") { return .dmg }
        if [".tar.gz", ".tgz", ".tar.bz2", ".tbz", ".tar.xz", ".tar"].contains(where: name.hasSuffix) { return .tar }

        // Sem extensão confiável: olha os primeiros bytes
        if let h = try? FileHandle(forReadingFrom: file), let head = try? h.read(upToCount: 4) {
            try? h.close()
            if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return .zip }
            if head.starts(with: Array("xar!".utf8)) { return .pkg }
        }
        return .dmg
    }

    private func openPackage(_ pkg: URL, keepingWorkDir keep: inout Bool) throws -> InstallOutcome {
        try Verifier.checkPackageSignature(pkg)
        if dryRun { return .verifiedOnly }
        keep = true // o Instalador do macOS ainda vai ler o arquivo
        NSWorkspace.shared.open(pkg)
        return .openedPackage
    }

    private func findApp(in root: URL) -> URL? {
        let apps = findFiles(in: root, extensions: ["app"])
        return apps.first { url in
            let plist = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
            return plist?["CFBundleIdentifier"] as? String == app.bundleID
        }
    }

    private func findFile(in root: URL, extensions: Set<String>) -> URL? {
        findFiles(in: root, extensions: extensions).first
    }

    /// Busca rasa (até 3 níveis), sem entrar dentro de pacotes .app
    private func findFiles(in root: URL, extensions: Set<String>) -> [URL] {
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        for case let url as URL in e {
            if e.level > 3 { e.skipDescendants(); continue }
            // ignora o atalho para /Applications que vem nos DMGs
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
            if extensions.contains(url.pathExtension.lowercased()) { found.append(url) }
        }
        return found
    }

    // MARK: - Troca do app

    private func quitRunningInstances() async throws -> Bool {
        let running = AppQuitter.running(bundleIDs: [app.bundleID])
            .filter { $0.bundleURL?.standardizedFileURL == app.url.standardizedFileURL }
        return try await AppQuitter.quit(running)
    }

    private func replace(with newApp: URL) async throws {
        let dest = app.url
        let staging = dest.deletingLastPathComponent()
            .appendingPathComponent(".\(dest.lastPathComponent).atualizador-novo")
        try? fm.removeItem(at: staging)

        do {
            try Shell.run("/usr/bin/ditto", [newApp.path, staging.path])
            var trashed: NSURL?
            // a versão antiga vai para o Lixo, dá para recuperar
            try fm.trashItem(at: dest, resultingItemURL: &trashed)
            do {
                try fm.moveItem(at: staging, to: dest)
            } catch {
                if let t = trashed as URL? { try? fm.moveItem(at: t, to: dest) }
                throw error
            }
        } catch {
            try? fm.removeItem(at: staging)
            // App de outro dono (ex.: root): pede senha de administrador
            try await replaceAsAdmin(newApp: newApp, dest: dest)
        }
    }

    private func replaceAsAdmin(newApp: URL, dest: URL) async throws {
        let q = AdminRunner.quote
        let backup = "/private/tmp/atualizador-backup-\(UUID().uuidString).app"
        try await AdminRunner.run("""
        /bin/mv \(q(dest.path)) \(q(backup)) && \
        if /usr/bin/ditto \(q(newApp.path)) \(q(dest.path)); then /bin/rm -rf \(q(backup)); \
        else /bin/mv \(q(backup)) \(q(dest.path)); exit 1; fi
        """)
    }
}
