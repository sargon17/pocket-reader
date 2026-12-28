import Foundation

/// Any JSON, so that a record of a kind this app does not know is read and kept without failing.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let x = try? value.decode(Bool.self) { self = .bool(x) }
        else if let x = try? value.decode(Int.self) { self = .int(x) }
        else if let x = try? value.decode(Double.self) { self = .double(x) }
        else if let x = try? value.decode(String.self) { self = .string(x) }
        else if let x = try? value.decode([JSONValue].self) { self = .array(x) }
        else { self = .object(try value.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let x): try value.encode(x)
        case .int(let x): try value.encode(x)
        case .double(let x): try value.encode(x)
        case .string(let x): try value.encode(x)
        case .array(let x): try value.encode(x)
        case .object(let x): try value.encode(x)
        }
    }

    public init(_ value: some Encodable) {
        self = (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))) ?? .null
    }

    /// This as a typed value, or nil when it does not fit. Extra fields are ignored.
    public func decoded<T: Decodable>(_ type: T.Type) -> T? {
        (try? JSONEncoder().encode(self)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

/// One record of `/sync`, sent or received. `rev` is only in what the server sends.
public struct SyncRecord: Codable, Equatable, Sendable {
    public var kind: String
    public var id: String
    public var at: Int
    public var rev: Int?
    public var deleted: Bool
    public var data: JSONValue

    public init(kind: String, id: String, at: Int, rev: Int? = nil, deleted: Bool = false, data: JSONValue) {
        self.kind = kind
        self.id = id
        self.at = at
        self.rev = rev
        self.deleted = deleted
        self.data = data
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        kind = try fields.decode(String.self, forKey: .kind)
        id = try fields.decode(String.self, forKey: .id)
        at = try fields.decode(Int.self, forKey: .at)
        rev = try fields.decodeIfPresent(Int.self, forKey: .rev)
        deleted = try fields.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        data = try fields.decodeIfPresent(JSONValue.self, forKey: .data) ?? .null
    }

    var key: String { "\(kind)/\(id)" }
}

/// The body of `POST /sync`.
public struct SyncRequest: Encodable, Equatable, Sendable {
    public var since: Int
    public var changes: [SyncRecord]
    /// Not sent: the account and device that made this, so an answer that comes after a change of either is dropped.
    var user: String?
    var device: String?

    private enum CodingKeys: String, CodingKey { case since, changes }
}

/// The answer to `POST /sync`.
public struct SyncResponse: Codable, Equatable, Sendable {
    public var rev: Int
    public var more: Bool
    public var changes: [SyncRecord]

    public init(rev: Int, more: Bool, changes: [SyncRecord]) {
        self.rev = rev
        self.more = more
        self.changes = changes
    }
}

/// `data` of a `book`.
public struct BookData: Codable, Equatable, Sendable {
    public var key: String
    public var title: String
    public var author: String?
    public var length: Int
    public var urls: [String]?
    public var added: Int

    public init(key: String, title: String, author: String? = nil, length: Int, urls: [String]? = nil, added: Int) {
        self.key = key
        self.title = title
        self.author = author
        self.length = length
        self.urls = urls
        self.added = added
    }
}

/// `data` of a `day`: what one device read on one day, by book id.
public struct DayData: Codable, Equatable, Sendable {
    public var books: [String: Spent]
}

/// `data` of a `device`: all that one device has read.
public struct DeviceData: Codable, Equatable, Sendable {
    public var before: Spent
    public var totals: [String: Spent]
}

/// `data` of a `content`: the book's zip on the server.
public struct ContentData: Codable, Equatable, Sendable {
    public var sha256: String
    public var bytes: Int
}
