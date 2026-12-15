import CryptoKit
import Foundation
import Security

/// Verificações de segurança antes de instalar qualquer coisa.
enum Verifier {
    /// Confere o SHA-256 publicado pelo Homebrew.
    static func checkSHA256(of file: URL, expected: String) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expected.lowercased() else { throw InstallError.checksumMismatch }
    }

    /// Confere o SHA-512 (em base64) publicado pelo electron-updater.
    static func checkSHA512(of file: URL, expectedBase64: String) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA512()
        while let chunk = try handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        guard Data(hasher.finalize()).base64EncodedString() == expectedBase64 else {
            throw InstallError.checksumMismatch
        }
    }

    /// Confere a assinatura EdDSA do Sparkle usando a chave pública que o app instalado já tem.
    static func checkEdSignature(of file: URL, signature: String, publicKey: String) throws {
        guard let keyData = Data(base64Encoded: publicKey),
              let sigData = Data(base64Encoded: signature),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
        else { throw InstallError.signatureInvalid("assinatura EdDSA ilegível") }

        let data = try Data(contentsOf: file, options: .alwaysMapped)
        guard key.isValidSignature(sigData, for: data) else {
            throw InstallError.signatureInvalid("assinatura EdDSA do Sparkle não confere")
        }
    }

    /// Team ID (desenvolvedor) que assinou o app. Com `validate`, exige assinatura íntegra.
    static func teamID(of app: URL, validate: Bool) throws -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode
        else { throw InstallError.signatureInvalid("não foi possível ler a assinatura") }

        if validate {
            let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures)
                | UInt32(kSecCSStrictValidate)
                | UInt32(kSecCSCheckNestedCode))
            let status = SecStaticCodeCheckValidity(code, flags, nil)
            guard status == errSecSuccess else {
                throw InstallError.signatureInvalid("assinatura de código inválida (\(status))")
            }
        }

        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// O app novo precisa ser do mesmo desenvolvedor do app instalado.
    static func checkSameDeveloper(installed: URL, candidate: URL) throws {
        let newTeam = try teamID(of: candidate, validate: true)
        // Se o app instalado não tem Team ID (sem assinatura/ad-hoc), basta a assinatura nova ser válida
        if let expected = (try? teamID(of: installed, validate: false)) ?? nil {
            guard newTeam == expected else {
                throw InstallError.teamMismatch(expected: expected, got: newTeam ?? "sem assinatura")
            }
        }
    }

    /// Instaladores .pkg precisam estar assinados por um certificado de desenvolvedor da Apple.
    static func checkPackageSignature(_ pkg: URL) throws {
        let output = try Shell.run("/usr/sbin/pkgutil", ["--check-signature", pkg.path])
        guard output.contains("signed by a developer certificate issued by Apple")
                || output.contains("signed by a certificate trusted by macOS")
                || output.contains("Status: signed Apple Software")
        else { throw InstallError.signatureInvalid("o pacote .pkg não tem assinatura confiável") }
    }
}

enum Shell {
    @discardableResult
    static func run(_ path: String, _ args: [String], input: String? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let inPipe = Pipe()
        p.standardInput = input == nil ? FileHandle.nullDevice : inPipe
        try p.run()
        if let input {
            inPipe.fileHandleForWriting.write(Data(input.utf8))
            try? inPipe.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            let name = (path as NSString).lastPathComponent
            throw InstallError.commandFailed("\(name): \(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))")
        }
        return text
    }
}
