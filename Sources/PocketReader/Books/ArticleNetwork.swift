import Foundation
import Network
import Security
import Darwin

enum ArticleNetwork {
    enum Failure: LocalizedError {
        case address, download, size, response, timeout
        var errorDescription: String? {
            switch self {
            case .address: "Use a public HTTPS article URL."
            case .download: "The website could not be reached."
            case .size: "The download exceeds the import limit."
            case .response: "The website did not return a readable response."
            case .timeout: "The website took too long to respond."
            }
        }
    }

    struct Payload {
        var url: URL
        var contentType: String
        var data: Data
    }

    static func fetch(_ url: URL, maxBytes: Int, accepts: Set<String>) async throws -> Payload {
        var current = url
        for _ in 0..<5 {
            try Task.checkCancellation()
            let targets = try await Resolver().targets(for: current)
            var fallback: Request.Response?
            for target in targets {
                do {
                    fallback = try await Request(target: target, maximum: maxBytes, accepts: accepts).load()
                    break
                } catch Failure.download where target.address != targets.last?.address {
                    try Task.checkCancellation()
                } catch Failure.timeout where target.address != targets.last?.address {
                    try Task.checkCancellation()
                }
            }
            guard let response = fallback else { throw Failure.download }
            if let redirect = response.redirect {
                guard let next = URL(string: redirect, relativeTo: current)?.absoluteURL else {
                    throw Failure.response
                }
                current = next
            } else {
                return Payload(url: current, contentType: response.contentType, data: response.data)
            }
        }
        throw Failure.response
    }

    private struct Target: Sendable {
        var hostname: String
        var address: String
        var path: String
    }

    private static func resolve(_ url: URL) throws -> [Target] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil, (components.port ?? 443) == 443,
              let host = url.host, host.contains("."), !host.hasSuffix("."),
              host.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                   (97...122).contains($0) || $0 == 45 || $0 == 46 }),
              ![".localhost", ".local", ".internal", ".invalid", ".test", ".onion", ".home.arpa"].contains(where: host.lowercased().hasSuffix)
        else { throw Failure.address }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &first) == 0, let first else { throw Failure.download }
        defer { freeaddrinfo(first) }
        var next: UnsafeMutablePointer<addrinfo>? = first
        var addresses = [String]()
        while let entry = next {
            let item = entry.pointee
            next = item.ai_next
            guard let socket = item.ai_addr else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(socket, item.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0,
                              NI_NUMERICHOST) == 0 else { continue }
            let address = String(cString: buffer)
            guard isPublic(address) else { throw Failure.address }
            addresses.append(address)
        }
        let preferred = [addresses.first { IPv4Address($0) != nil },
                         addresses.first { IPv6Address($0) != nil }].compactMap { $0 }
        guard !preferred.isEmpty else { throw Failure.address }
        var path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery { path += "?" + query }
        guard path.utf8.count <= 8192, path.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else {
            throw Failure.address
        }
        return preferred.map { Target(hostname: host, address: $0, path: path) }
    }

    private static func isPublic(_ address: String) -> Bool {
        if let v4 = IPv4Address(address) {
            let ip = Array(v4.rawValue)
            switch (ip[0], ip[1], ip[2]) {
            case (0, _, _), (10, _, _), (100, 64...127, _), (127, _, _), (169, 254, _),
                 (172, 16...31, _), (192, 0, _), (192, 88, 99), (192, 168, _),
                 (198, 18...19, _), (198, 51, 100), (203, 0, 113), (224...255, _, _):
                return false
            default: return true
            }
        }
        guard let v6 = IPv6Address(address) else { return false }
        let ip = Array(v6.rawValue)
        // Public global unicast only. Exclude transition and special-purpose ranges.
        guard (0x20...0x3f).contains(ip[0]) else { return false }
        if ip[0] == 0x20 && ip[1] == 0x02 { return false }
        if ip[0] == 0x20 && ip[1] == 0x01 &&
            (ip[2] < 2 || (ip[2] == 0x0d && ip[3] == 0xb8)) { return false }
        return !(ip[0] == 0x3f && ip[1] == 0xff)
    }

    private final class Resolver: @unchecked Sendable {
        private let lock = NSLock()
        private var completion: CheckedContinuation<[Target], Error>?
        private var cancelled = false

        func targets(for url: URL) async throws -> [Target] {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.lock()
                    guard !cancelled else {
                        lock.unlock()
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    completion = continuation
                    lock.unlock()
                    DispatchQueue.global(qos: .utility).async { [self] in
                        finish(Result { try resolve(url) })
                    }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [weak self] in
                        self?.finish(.failure(Failure.timeout))
                    }
                }
            } onCancel: {
                self.finish(.failure(CancellationError()))
            }
        }

        private func finish(_ result: Result<[Target], Error>) {
            lock.lock()
            cancelled = true
            let continuation = completion
            completion = nil
            lock.unlock()
            continuation?.resume(with: result)
        }
    }

    private final class Request: @unchecked Sendable {
        struct Response {
            var redirect: String? = nil
            var contentType = ""
            var data = Data()
        }

        private let queue = DispatchQueue(label: "dev.pocketreader.article-request")
        private let connection: NWConnection
        private let target: Target
        private let maximum: Int
        private let accepts: Set<String>
        private var completion: CheckedContinuation<Response, Error>?
        private var cancelled = false
        private var response = Response()
        private var headersRead = false
        private var contentLength: Int?
        private var chunked = false
        private var buffer = Data()
        private var chunkLength: Int?
        private let newline = Data([13, 10])
        private let headerEnd = Data([13, 10, 13, 10])

        init(target: Target, maximum: Int, accepts: Set<String>) {
            self.target = target
            self.maximum = maximum
            self.accepts = accepts
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, target.hostname)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
                let serverTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                let policy = SecPolicyCreateSSL(true, target.hostname as CFString)
                guard SecTrustSetPolicies(serverTrust, policy) == errSecSuccess else {
                    complete(false)
                    return
                }
                complete(SecTrustEvaluateWithError(serverTrust, nil))
            }, DispatchQueue(label: "dev.pocketreader.article-trust"))
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            // The connection uses the validated numeric endpoint. TLS and HTTP retain the publisher hostname.
            connection = NWConnection(host: NWEndpoint.Host(target.address), port: .https, using: parameters)
        }

        func load() async throws -> Response {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async { [self] in
                        guard !self.cancelled else {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        self.completion = continuation
                        self.connection.stateUpdateHandler = { [weak self] state in
                            switch state {
                            case .ready: self?.send()
                            case .failed: self?.finish(.failure(Failure.download))
                            default: break
                            }
                        }
                        self.connection.start(queue: self.queue)
                        self.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                            self?.finish(.failure(Failure.timeout))
                        }
                    }
                }
            } onCancel: {
                self.queue.async { [self] in
                    self.cancelled = true
                    self.finish(.failure(CancellationError()))
                }
            }
        }

        private func finish(_ result: Result<Response, Error>) {
            guard let completion else { return }
            self.completion = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            completion.resume(with: result)
        }

        private func send() {
            let headers = [
                "GET \(target.path) HTTP/1.1",
                "Host: \(target.hostname)",
                "User-Agent: PocketReader/1.0",
                "Accept: \(accepts.sorted().joined(separator: ", "))",
                "Accept-Encoding: identity",
                "Connection: close",
                "", ""
            ]
            connection.send(content: Data(headers.joined(separator: "\r\n").utf8),
                            completion: .contentProcessed { [weak self] error in
                if error == nil { self?.receive() }
                else { self?.finish(.failure(Failure.download)) }
            })
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, ended, error in
                guard let self, self.completion != nil else { return }
                if let data { self.buffer.append(data) }
                do {
                    if try self.consume(ended: ended) { self.finish(.success(self.response)) }
                    else if ended || error != nil { self.finish(.failure(Failure.download)) }
                    else { self.receive() }
                } catch { self.finish(.failure(error)) }
            }
        }

        private func consume(ended: Bool) throws -> Bool {
            if !headersRead {
                guard let delimiter = buffer.range(of: headerEnd) else {
                    if buffer.count > 32768 { throw Failure.response }
                    return false
                }
                guard delimiter.lowerBound - buffer.startIndex <= 32768,
                      let header = String(data: buffer[..<delimiter.lowerBound], encoding: .isoLatin1)
                else { throw Failure.response }
                buffer.removeFirst(delimiter.upperBound - buffer.startIndex)
                let lines = header.components(separatedBy: "\r\n")
                let start = lines[0].split(separator: " ")
                guard start.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(start[0]),
                      let status = Int(start[1]) else { throw Failure.response }
                var fields = [String: String]()
                for line in lines.dropFirst() {
                    let field = line.split(separator: ":", maxSplits: 1)
                    if field.count == 2 { fields[field[0].lowercased()] = field[1].trimmingCharacters(in: .whitespaces) }
                }
                if [301, 302, 303, 307, 308].contains(status), let location = fields["location"] {
                    response.redirect = location
                    return true
                }
                guard status == 200,
                      let type = fields["content-type"],
                      let mime = type.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased(),
                      accepts.contains(mime),
                      (fields["content-encoding"] ?? "identity").lowercased() == "identity"
                else { throw Failure.response }
                response.contentType = type
                if let encoding = fields["transfer-encoding"] {
                    guard encoding.lowercased() == "chunked" else { throw Failure.response }
                    chunked = true
                } else if let length = fields["content-length"] {
                    guard let count = Int(length), count > 0 else { throw Failure.response }
                    guard count <= maximum else { throw Failure.size }
                    contentLength = count
                }
                headersRead = true
            }
            guard chunked else {
                if response.data.count + buffer.count > maximum { throw Failure.size }
                response.data.append(buffer)
                buffer.removeAll(keepingCapacity: true)
                if let contentLength {
                    guard response.data.count <= contentLength else { throw Failure.response }
                    return response.data.count == contentLength
                }
                return ended
            }
            while true {
                if chunkLength == nil {
                    guard let delimiter = buffer.range(of: newline) else {
                        if buffer.count > 256 { throw Failure.response }
                        return false
                    }
                    guard delimiter.lowerBound - buffer.startIndex <= 256,
                          let line = String(data: buffer[..<delimiter.lowerBound], encoding: .ascii),
                          let size = line.split(separator: ";").first.flatMap({ Int($0, radix: 16) }),
                          size >= 0 else { throw Failure.response }
                    buffer.removeFirst(delimiter.upperBound - buffer.startIndex)
                    if size == 0 { return true }
                    guard size <= maximum - response.data.count else { throw Failure.size }
                    chunkLength = size
                }
                guard let size = chunkLength, buffer.count >= size + 2 else { return false }
                guard buffer[(buffer.startIndex + size)..<(buffer.startIndex + size + 2)] == newline else { throw Failure.response }
                response.data.append(buffer.prefix(size))
                buffer.removeFirst(size + 2)
                chunkLength = nil
            }
        }
    }
}
