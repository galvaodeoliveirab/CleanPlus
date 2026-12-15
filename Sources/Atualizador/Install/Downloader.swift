import Foundation

/// Baixa um arquivo para uma pasta, informando o progresso.
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let directory: URL
    private let onProgress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var sourceURL: URL?

    private init(directory: URL, onProgress: @escaping @Sendable (Double) -> Void) {
        self.directory = directory
        self.onProgress = onProgress
    }

    static func download(_ url: URL, into directory: URL,
                         onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let d = Downloader(directory: directory, onProgress: onProgress)
        return try await d.start(url)
    }

    private func start(_ url: URL) async throws -> URL {
        sourceURL = url
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                continuation = cont
                let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
                self.session = session
                var request = URLRequest(url: url)
                request.setValue("Atualizador/0.2", forHTTPHeaderField: "User-Agent")
                session.downloadTask(with: request).resume()
            }
        } onCancel: {
            session?.invalidateAndCancel()
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        c.resume(with: result)
        session?.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(InstallError.downloadFailed("HTTP \(http.statusCode)")))
            return
        }
        var name = downloadTask.response?.suggestedFilename ?? sourceURL?.lastPathComponent ?? "download"
        name = name.replacingOccurrences(of: "/", with: "_")
        let dest = directory.appendingPathComponent(name)
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: location, to: dest)
            finish(.success(dest))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(InstallError.downloadFailed(error.localizedDescription)))
        }
    }
}
