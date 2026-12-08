import Crypto
import Foundation

/// A backup file stored on a server.
public struct RemoteFile: Sendable, Hashable, Identifiable {
    public var name: String
    public var size: Int?
    public var modified: Date?
    public var id: String { name }

    public init(name: String, size: Int? = nil, modified: Date? = nil) {
        self.name = name
        self.size = size
        self.modified = modified
    }
}

public enum RemoteStorageError: LocalizedError, Equatable {
    case invalidURL
    case unauthorized
    case notFound
    case http(status: Int, message: String?)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: "The server address is not valid."
        case .unauthorized: "The server refused the user name, password or key."
        case .notFound: "The file or folder doesn’t exist on the server."
        case let .http(status, message): "The server answered with status \(status)" + (message.map { ": \($0)" } ?? ".")
        }
    }
}

/// Where backups are kept: list, upload, download and delete files in one folder.
public protocol RemoteStorage: Sendable {
    func list() async throws -> [RemoteFile]
    func upload(_ data: Data, name: String) async throws
    func download(name: String) async throws -> Data
    func delete(name: String) async throws
}

private func checked(_ data: Data, _ response: URLResponse, allowing extra: Set<Int> = []) throws -> Data {
    guard let http = response as? HTTPURLResponse else { throw RemoteStorageError.http(status: 0, message: nil) }
    if (200..<300).contains(http.statusCode) || extra.contains(http.statusCode) { return data }
    switch http.statusCode {
    case 401, 403: throw RemoteStorageError.unauthorized
    case 404: throw RemoteStorageError.notFound
    default:
        let text = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw RemoteStorageError.http(status: http.statusCode, message: text.isEmpty ? nil : text)
    }
}

// MARK: - WebDAV

public struct WebDAVConfiguration: Sendable, Hashable {
    /// The folder backups go in.
    public var folderURL: URL
    public var username: String
    public var password: String

    public init(folderURL: URL, username: String, password: String) {
        self.folderURL = folderURL
        self.username = username
        self.password = password
    }

    /// Reads a folder address as typed, adding `https://` and a trailing slash.
    public static func folderURL(from text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        if !text.hasSuffix("/") { text += "/" }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else { return nil }
        return url
    }
}

public struct WebDAVClient: RemoteStorage {
    public let configuration: WebDAVConfiguration
    private let session: URLSession

    public init(configuration: WebDAVConfiguration, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    private func request(_ method: String, url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 120
        if !configuration.username.isEmpty || !configuration.password.isEmpty {
            let token = Data("\(configuration.username):\(configuration.password)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func fileURL(_ name: String) -> URL {
        configuration.folderURL.appending(path: name, directoryHint: .notDirectory)
    }

    public func list() async throws -> [RemoteFile] {
        var request = request("PROPFIND", url: configuration.folderURL)
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>
            """.utf8)
        do {
            let (data, response) = try await session.data(for: request)
            return Self.files(inMultistatus: try checked(data, response), folder: configuration.folderURL)
        } catch RemoteStorageError.notFound {
            return []
        }
    }

    public func upload(_ data: Data, name: String) async throws {
        try await makeFolder()
        var request = request("PUT", url: fileURL(name))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (body, response) = try await session.upload(for: request, from: data)
        _ = try checked(body, response)
    }

    public func download(name: String) async throws -> Data {
        let (data, response) = try await session.data(for: request("GET", url: fileURL(name)))
        return try checked(data, response)
    }

    public func delete(name: String) async throws {
        let (data, response) = try await session.data(for: request("DELETE", url: fileURL(name)))
        _ = try checked(data, response, allowing: [404])
    }

    /// Creates the folder; a folder that already exists answers 405.
    private func makeFolder() async throws {
        let (data, response) = try await session.data(for: request("MKCOL", url: configuration.folderURL))
        _ = try checked(data, response, allowing: [405])
    }

    /// The files in a PROPFIND answer, leaving out folders.
    static func files(inMultistatus data: Data, folder: URL) -> [RemoteFile] {
        let parser = MultistatusParser()
        let xml = XMLParser(data: data)
        xml.shouldProcessNamespaces = true
        xml.delegate = parser
        xml.parse()
        let folderPath = folder.path(percentEncoded: false)
        return parser.responses.compactMap { item in
            guard !item.isCollection else { return nil }
            let path = URL(string: item.href, relativeTo: folder)?.path(percentEncoded: false) ?? item.href.removingPercentEncoding ?? item.href
            guard path != folderPath, let name = path.split(separator: "/").last.map(String.init), !name.isEmpty else { return nil }
            return RemoteFile(name: name, size: item.length, modified: item.modified.flatMap(Self.httpDate))
        }
        .sorted { $0.name < $1.name }
    }

    static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text.trimmingCharacters(in: .whitespaces))
    }
}

private final class MultistatusParser: NSObject, XMLParserDelegate {
    struct Item {
        var href = ""
        var isCollection = false
        var length: Int?
        var modified: String?
    }

    var responses: [Item] = []
    private var current: Item?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "response": current = Item()
        case "collection": current?.isCollection = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href": current?.href = value
        case "getcontentlength": current?.length = Int(value)
        case "getlastmodified": current?.modified = value
        case "response":
            if let current { responses.append(current) }
            current = nil
        default: break
        }
        text = ""
    }
}

// MARK: - S3

public struct S3Configuration: Sendable, Hashable {
    /// The service address, such as `https://s3.us-east-1.amazonaws.com`, or
    /// an S3-compatible server (Cloudflare R2, MinIO, …).
    public var endpoint: URL
    public var region: String
    public var bucket: String
    /// A folder inside the bucket, such as `parlo/`; may be empty.
    public var prefix: String
    public var accessKeyID: String
    public var secretAccessKey: String
    /// Puts the bucket in the path (`endpoint/bucket/key`) instead of the host name.
    public var usesPathStyle: Bool

    public init(endpoint: URL, region: String, bucket: String, prefix: String, accessKeyID: String, secretAccessKey: String, usesPathStyle: Bool) {
        self.endpoint = endpoint
        self.region = region
        self.bucket = bucket
        self.prefix = prefix
        self.accessKeyID = accessKeyID
        self.secretAccessKey = secretAccessKey
        self.usesPathStyle = usesPathStyle
    }

    /// The endpoint as typed, or AWS's endpoint for the region when empty.
    public static func endpoint(from text: String, region: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            let region = region.trimmingCharacters(in: .whitespaces)
            text = "https://s3.\(region.isEmpty ? "us-east-1" : region).amazonaws.com"
        }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.host != nil else { return nil }
        return url
    }

    /// The prefix with exactly one trailing slash, or empty.
    var normalizedPrefix: String {
        let trimmed = prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return trimmed.isEmpty ? "" : trimmed + "/"
    }

    /// The URL of an object key, or of the bucket for an empty key.
    func url(key: String, query: [(String, String)] = []) -> URL? {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false), let host = components.host else { return nil }
        let basePath = components.percentEncodedPath.hasSuffix("/") ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        let encodedKey = key.split(separator: "/", omittingEmptySubsequences: false).map { AWSSignatureV4.encode(String($0)) }.joined(separator: "/")
        if usesPathStyle {
            components.percentEncodedPath = basePath + "/" + AWSSignatureV4.encode(bucket) + (key.isEmpty ? "" : "/" + encodedKey)
        } else {
            components.host = "\(bucket).\(host)"
            components.percentEncodedPath = basePath + "/" + encodedKey
        }
        components.percentEncodedQuery = query.isEmpty ? nil : query.map { "\(AWSSignatureV4.encode($0.0))=\(AWSSignatureV4.encode($0.1))" }.joined(separator: "&")
        return components.url
    }
}

public struct S3Client: RemoteStorage {
    public let configuration: S3Configuration
    private let session: URLSession

    public init(configuration: S3Configuration, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    private func signedRequest(_ method: String, key: String, query: [(String, String)] = [], body: Data = Data()) throws -> URLRequest {
        guard let url = configuration.url(key: key, query: query) else { throw RemoteStorageError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 120
        AWSSignatureV4.sign(
            &request,
            body: body,
            accessKeyID: configuration.accessKeyID,
            secretAccessKey: configuration.secretAccessKey,
            region: configuration.region.isEmpty ? "us-east-1" : configuration.region,
            service: "s3"
        )
        return request
    }

    public func list() async throws -> [RemoteFile] {
        var files: [RemoteFile] = []
        var token: String?
        repeat {
            var query = [("list-type", "2"), ("prefix", configuration.normalizedPrefix)]
            if let token { query.append(("continuation-token", token)) }
            let (data, response) = try await session.data(for: try signedRequest("GET", key: "", query: query))
            let page = Self.listing(from: try checked(data, response))
            files += page.files.compactMap { file in
                let name = String(file.name.dropFirst(configuration.normalizedPrefix.count))
                guard !name.isEmpty, !name.contains("/") else { return nil }
                return RemoteFile(name: name, size: file.size, modified: file.modified)
            }
            token = page.nextToken
        } while token != nil && files.count < 10_000
        return files.sorted { $0.name < $1.name }
    }

    public func upload(_ data: Data, name: String) async throws {
        var request = try signedRequest("PUT", key: configuration.normalizedPrefix + name, body: data)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (body, response) = try await session.upload(for: request, from: data)
        _ = try checked(body, response)
    }

    public func download(name: String) async throws -> Data {
        let (data, response) = try await session.data(for: try signedRequest("GET", key: configuration.normalizedPrefix + name))
        return try checked(data, response)
    }

    public func delete(name: String) async throws {
        let (data, response) = try await session.data(for: try signedRequest("DELETE", key: configuration.normalizedPrefix + name))
        _ = try checked(data, response, allowing: [404])
    }

    /// Keys in a ListObjectsV2 answer, and the token for the next page.
    static func listing(from data: Data) -> (files: [RemoteFile], nextToken: String?) {
        let parser = ListBucketParser()
        let xml = XMLParser(data: data)
        xml.shouldProcessNamespaces = true
        xml.delegate = parser
        xml.parse()
        return (parser.files, parser.isTruncated ? parser.nextToken : nil)
    }
}

private final class ListBucketParser: NSObject, XMLParserDelegate {
    var files: [RemoteFile] = []
    var isTruncated = false
    var nextToken: String?
    private var current: RemoteFile?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if name == "Contents" { current = RemoteFile(name: "") }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "Key": current?.name = value
        case "Size": current?.size = Int(value)
        case "LastModified": current?.modified = try? Date(value, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: value.contains(".")))
        case "Contents":
            if let current { files.append(current) }
            current = nil
        case "IsTruncated": isTruncated = value == "true"
        case "NextContinuationToken": nextToken = value
        default: break
        }
        text = ""
    }
}

/// AWS Signature Version 4 for requests with the payload hash in a header.
public enum AWSSignatureV4 {
    /// Percent-encodes everything except unreserved characters, as SigV4 requires.
    static func encode(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func sign(_ request: inout URLRequest, body: Data, accessKeyID: String, secretAccessKey: String, region: String, service: String, date: Date = .now) {
        let payloadHash = hex(SHA256.hash(data: body))
        let (amzDate, day) = timestamps(date)
        request.setValue(payloadHash, forHTTPHeaderField: "x-amz-content-sha256")
        request.setValue(amzDate, forHTTPHeaderField: "x-amz-date")
        let signature = self.signature(for: request, payloadHash: payloadHash, secretAccessKey: secretAccessKey, region: region, service: service, amzDate: amzDate, day: day)
        request.setValue(
            "AWS4-HMAC-SHA256 Credential=\(accessKeyID)/\(day)/\(region)/\(service)/aws4_request, SignedHeaders=\(signature.signedHeaders), Signature=\(signature.value)",
            forHTTPHeaderField: "Authorization"
        )
    }

    static func timestamps(_ date: Date) -> (amzDate: String, day: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = String(format: "%04d%02d%02d", parts.year!, parts.month!, parts.day!)
        return (day + String(format: "T%02d%02d%02dZ", parts.hour!, parts.minute!, parts.second!), day)
    }

    /// The request's canonical form: method, path, query, signed headers and payload hash.
    static func canonicalRequest(for request: URLRequest, payloadHash: String) -> (text: String, signedHeaders: String) {
        let url = request.url!
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = components?.percentEncodedPath ?? "/"
        var pairs: [(name: String, value: String)] = []
        for item in components?.percentEncodedQueryItems ?? [] {
            let name = item.name.removingPercentEncoding ?? item.name
            let raw = item.value ?? ""
            let value = raw.removingPercentEncoding ?? raw
            pairs.append((encode(name), encode(value)))
        }
        pairs.sort { lhs, rhs in lhs.name == rhs.name ? lhs.value < rhs.value : lhs.name < rhs.name }
        let query = pairs.map { pair in pair.name + "=" + pair.value }.joined(separator: "&")
        var headers: [String: String] = [:]
        var host = url.host ?? ""
        if let port = url.port, !(url.scheme == "https" && port == 443), !(url.scheme == "http" && port == 80) {
            host += ":\(port)"
        }
        headers["host"] = host
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            let name = name.lowercased()
            guard name.hasPrefix("x-amz-") || name == "range" || name == "content-md5" else { continue }
            headers[name] = value.trimmingCharacters(in: .whitespaces).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        }
        let names = headers.keys.sorted()
        let canonicalHeaders = names.map { "\($0):\(headers[$0]!)\n" }.joined()
        let signedHeaders = names.joined(separator: ";")
        let text = [request.httpMethod ?? "GET", path.isEmpty ? "/" : path, query, canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        return (text, signedHeaders)
    }

    static func signature(for request: URLRequest, payloadHash: String, secretAccessKey: String, region: String, service: String, amzDate: String, day: String) -> (value: String, signedHeaders: String) {
        let canonical = canonicalRequest(for: request, payloadHash: payloadHash)
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let stringToSign = ["AWS4-HMAC-SHA256", amzDate, scope, hex(SHA256.hash(data: Data(canonical.text.utf8)))].joined(separator: "\n")
        var key = SymmetricKey(data: Data("AWS4\(secretAccessKey)".utf8))
        for part in [day, region, service, "aws4_request"] {
            key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: key)))
        }
        let signature = HMAC<SHA256>.authenticationCode(for: Data(stringToSign.utf8), using: key)
        return (hex(signature), canonical.signedHeaders)
    }
}
