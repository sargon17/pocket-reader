import Foundation

/// A large download with progress, checked by size and SHA-256 before it is put in place.
enum FileDownload {
    /// Yields 0…1 and finishes when `final` is ready. Cancelling the consumer cancels the download.
    static func run(from url: URL, to final: URL, bytes: Int, sha256: String) -> AsyncThrowingStream<Double, Error> {
        AsyncThrowingStream { out in
            let task = URLSession.shared.downloadTask(with: url) { temp, response, error in
                // `temp` is deleted when this handler returns.
                out.finish(throwing: Result {
                    if let error { throw error }
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw VoiceError.http(http.statusCode)
                    }
                    try VoiceDownloader.install(temp!, as: final, bytes: bytes, sha256: sha256)
                }.failure)
            }
            let progress = task.progress.observe(\.fractionCompleted) { p, _ in out.yield(p.fractionCompleted) }
            out.onTermination = { _ in progress.invalidate(); task.cancel() }
            task.resume()
        }
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let e) = self { e } else { nil } }
}
