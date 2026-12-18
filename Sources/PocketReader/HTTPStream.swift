import Foundation

/// Streams an HTTP response body as Data blocks, as the server sends them.
/// (URLSession.AsyncBytes hands out single bytes; iterating those on the main actor was
/// the bottleneck: 2.3× real time instead of the server's ~5×.)
final class HTTPStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private var session: URLSession?

    static func stream(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        let delegate = HTTPStream()
        return AsyncThrowingStream { cont in
            delegate.continuation = cont
            let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
            delegate.session = session
            let task = session.dataTask(with: request)
            cont.onTermination = { _ in task.cancel(); session.invalidateAndCancel() }
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            continuation?.finish(throwing: NSError(domain: "PocketReader", code: code,
                                                   userInfo: [NSLocalizedDescriptionKey: "TTS HTTP \(code)"]))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { continuation?.finish(throwing: error) } else { continuation?.finish() }
        session.finishTasksAndInvalidate()
    }
}
