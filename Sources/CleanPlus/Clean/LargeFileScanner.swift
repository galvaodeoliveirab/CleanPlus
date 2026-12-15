import Foundation
import UniformTypeIdentifiers

struct LargeFile: Identifiable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case video = "Vídeos", diskImage = "Imagens de disco", archive = "Compactados",
             audio = "Áudio", image = "Imagens", document = "Documentos", other = "Outros"

        var icon: String {
            switch self {
            case .video: return "film"
            case .diskImage: return "opticaldiscdrive"
            case .archive: return "doc.zipper"
            case .audio: return "waveform"
            case .image: return "photo"
            case .document: return "doc.richtext"
            case .other: return "doc"
            }
        }
    }

    var id: String { url.path }
    let url: URL
    let size: Int64
    let kind: Kind
    let lastUsed: Date?
    var advice: Advice
    var lastUsedSort: Double { lastUsed?.timeIntervalSince1970 ?? 0 }
    var selected = false

    /// O quanto é seguro apagar, para o usuário não ter que adivinhar
    struct Advice: Sendable {
        enum Level: Int, Sendable { case safe = 0, likely = 1, review = 2 }
        let level: Level
        let text: String
    }
}

/// Encontra arquivos grandes na pasta do usuário. Usa o Spotlight (rápido) e,
/// se ele não responder, percorre as pastas.
enum LargeFileScanner {
    static func scan(minBytes: Int64) async -> [LargeFile] {
        let home = SearchLocations.home
        var paths = spotlight(minBytes: minBytes, in: home)
        if paths == nil { paths = walk(minBytes: minBytes, in: home) }
        let library = home.appendingPathComponent("Library").path + "/"
        let trash = home.appendingPathComponent(".Trash").path + "/"
        let fm = FileManager.default

        var files: [LargeFile] = []
        for path in Set(paths ?? []) {
            // nada de dentro da Biblioteca, do Lixo, de pacotes (.app, .photoslibrary…) ou oculto
            if path.hasPrefix(library) || path.hasPrefix(trash) { continue }
            if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            let url = URL(fileURLWithPath: path)
            if isInsidePackage(url) { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { continue }
            let v = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .contentTypeKey,
                                                       .contentAccessDateKey])
            let size = Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
            guard size >= minBytes else { continue }
            let k = kind(of: v?.contentType)
            let used = v?.contentAccessDate
            files.append(LargeFile(url: url, size: size, kind: k, lastUsed: used,
                                   advice: advice(for: url, kind: k, lastUsed: used, home: home)))
        }
        return files.sorted { $0.size > $1.size }
    }

    /// Dá uma recomendação por arquivo: instaladores e compactados baixados costumam
    /// sobrar; arquivos pessoais só são sugeridos se estão esquecidos há muito tempo.
    static func advice(for url: URL, kind: LargeFile.Kind, lastUsed: Date?, home: URL) -> LargeFile.Advice {
        let inDownloads = url.path.hasPrefix(home.appendingPathComponent("Downloads").path + "/")
        let ext = url.pathExtension.lowercased()
        let days = lastUsed.map { Int(Date().timeIntervalSince($0) / 86_400) }

        if ["dmg", "pkg", "mpkg", "xip", "iso"].contains(ext) {
            if let app = installedApp(matching: url) {
                return .init(level: .safe, text: "Instalador de \(app), que já está instalado: pode apagar")
            }
            return .init(level: inDownloads ? .likely : .review,
                         text: inDownloads ? "Instalador baixado: se já instalou, pode apagar" : "Imagem de disco: confira se ainda usa")
        }
        if kind == .archive && inDownloads {
            let extracted = FileManager.default.fileExists(atPath: url.deletingPathExtension().path)
            return .init(level: extracted ? .safe : .likely,
                         text: extracted ? "Compactado que já foi extraído ao lado: pode apagar"
                                         : "Compactado baixado: se já extraiu, pode apagar")
        }
        if let days, days >= 365 {
            return .init(level: .likely, text: "Não é aberto há \(days / 365) ano(s): talvez não precise mais")
        }
        if let days, days >= 180 {
            return .init(level: .review, text: "Não é aberto há \(days / 30) meses")
        }
        return .init(level: .review, text: inDownloads ? "Baixado recentemente: confira antes" : "Arquivo seu em uso: confira antes")
    }

    /// "Spotify-1.2.dmg" → "Spotify", se houver um app com esse nome em /Applications
    private static func installedApp(matching url: URL) -> String? {
        let base = url.deletingPathExtension().lastPathComponent.lowercased()
            .replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        let apps = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []
        return apps.filter { $0.hasSuffix(".app") }
            .map { String($0.dropLast(4)) }
            .filter { $0.count >= 3 && base.hasPrefix($0.lowercased().replacingOccurrences(of: "-", with: " ")) }
            .max { $0.count < $1.count }
    }

    private static func spotlight(minBytes: Int64, in folder: URL) -> [String]? {
        guard let out = try? Shell.run("/usr/bin/mdfind", ["-onlyin", folder.path, "kMDItemFSSize >= \(minBytes)"])
        else { return nil }
        let lines = out.split(separator: "\n").map(String.init).filter { $0.hasPrefix("/") }
        return lines.isEmpty ? nil : lines
    }

    private static func walk(minBytes: Int64, in folder: URL) -> [String] {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                     errorHandler: { _, _ in true }) else { return [] }
        var found: [String] = []
        let library = folder.appendingPathComponent("Library")
        for case let url as URL in e {
            if url == library { e.skipDescendants(); continue }
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  Int64(v.fileSize ?? 0) >= minBytes else { continue }
            found.append(url.path)
        }
        return found
    }

    private static func isInsidePackage(_ url: URL) -> Bool {
        var dir = url.deletingLastPathComponent()
        while dir.path != "/" && dir.pathComponents.count > 2 {
            if (try? dir.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { return true }
            dir = dir.deletingLastPathComponent()
        }
        return false
    }

    private static func kind(of type: UTType?) -> LargeFile.Kind {
        guard let type else { return .other }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .diskImage) || ["com.apple.disk-image-udif", "com.apple.installer-package-archive",
                                             "public.iso-image"].contains(type.identifier) { return .diskImage }
        if type.conforms(to: .archive) { return .archive }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .pdf) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet)
            || type.conforms(to: .text) { return .document }
        return .other
    }
}
