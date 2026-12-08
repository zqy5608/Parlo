import Foundation
import Testing
@testable import ParloKit

struct RemoteStorageTests {
    // MARK: Signature V4, with the examples from AWS's S3 documentation

    static let awsDate = Date(timeIntervalSince1970: 1_369_353_600) // 2013-05-24T00:00:00Z
    static let accessKey = "AKIAIOSFODNN7EXAMPLE"
    static let secretKey = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"

    @Test func signsGetObjectExample() {
        var request = URLRequest(url: URL(string: "https://examplebucket.s3.amazonaws.com/test.txt")!)
        request.httpMethod = "GET"
        request.setValue("bytes=0-9", forHTTPHeaderField: "Range")
        AWSSignatureV4.sign(&request, body: Data(), accessKeyID: Self.accessKey, secretAccessKey: Self.secretKey, region: "us-east-1", service: "s3", date: Self.awsDate)
        let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
        #expect(authorization == "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
        #expect(request.value(forHTTPHeaderField: "x-amz-content-sha256") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(request.value(forHTTPHeaderField: "x-amz-date") == "20130524T000000Z")
    }

    @Test func signsListObjectsExample() {
        var request = URLRequest(url: URL(string: "https://examplebucket.s3.amazonaws.com/?max-keys=2&prefix=J")!)
        request.httpMethod = "GET"
        AWSSignatureV4.sign(&request, body: Data(), accessKeyID: Self.accessKey, secretAccessKey: Self.secretKey, region: "us-east-1", service: "s3", date: Self.awsDate)
        #expect(request.value(forHTTPHeaderField: "Authorization")?.hasSuffix("Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7") == true)
    }

    @Test func canonicalQuerySortsAndEncodes() {
        var request = URLRequest(url: URL(string: "https://example.com/bucket?prefix=a%20b/&list-type=2&continuation-token=x%2By")!)
        request.httpMethod = "GET"
        let canonical = AWSSignatureV4.canonicalRequest(for: request, payloadHash: "hash")
        let lines = canonical.text.components(separatedBy: "\n")
        #expect(lines[1] == "/bucket")
        #expect(lines[2] == "continuation-token=x%2By&list-type=2&prefix=a%20b%2F")
    }

    // MARK: S3 addresses

    func s3(pathStyle: Bool, endpoint: String = "https://s3.eu-west-1.amazonaws.com") -> S3Configuration {
        S3Configuration(endpoint: URL(string: endpoint)!, region: "eu-west-1", bucket: "my-bucket", prefix: "/parlo/backups/", accessKeyID: "a", secretAccessKey: "b", usesPathStyle: pathStyle)
    }

    @Test func virtualHostedAddresses() {
        let configuration = s3(pathStyle: false)
        #expect(configuration.normalizedPrefix == "parlo/backups/")
        #expect(configuration.url(key: "parlo/backups/My File.json")?.absoluteString == "https://my-bucket.s3.eu-west-1.amazonaws.com/parlo/backups/My%20File.json")
        #expect(configuration.url(key: "", query: [("list-type", "2"), ("prefix", "parlo/")])?.absoluteString == "https://my-bucket.s3.eu-west-1.amazonaws.com/?list-type=2&prefix=parlo%2F")
    }

    @Test func pathStyleAddresses() {
        let configuration = s3(pathStyle: true, endpoint: "http://127.0.0.1:9000")
        #expect(configuration.url(key: "a.json")?.absoluteString == "http://127.0.0.1:9000/my-bucket/a.json")
        #expect(configuration.url(key: "")?.absoluteString == "http://127.0.0.1:9000/my-bucket")
    }

    @Test func endpointDefaultsToAWS() {
        #expect(S3Configuration.endpoint(from: "", region: "ap-northeast-1")?.absoluteString == "https://s3.ap-northeast-1.amazonaws.com")
        #expect(S3Configuration.endpoint(from: "minio.local:9000/", region: "")?.absoluteString == "https://minio.local:9000")
        #expect(S3Configuration.endpoint(from: "http://127.0.0.1:8768", region: "")?.absoluteString == "http://127.0.0.1:8768")
    }

    @Test func parsesBucketListing() {
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
              <Name>my-bucket</Name><Prefix>parlo/</Prefix><KeyCount>2</KeyCount><IsTruncated>true</IsTruncated>
              <NextContinuationToken>1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=</NextContinuationToken>
              <Contents><Key>parlo/Parlo-Backup-2026-03-01-0930.json</Key><LastModified>2026-03-01T09:30:00.000Z</LastModified><Size>2048</Size></Contents>
              <Contents><Key>parlo/older.json</Key><LastModified>2025-12-31T23:59:59Z</LastModified><Size>10</Size></Contents>
            </ListBucketResult>
            """
        let page = S3Client.listing(from: Data(xml.utf8))
        #expect(page.files.map(\.name) == ["parlo/Parlo-Backup-2026-03-01-0930.json", "parlo/older.json"])
        #expect(page.files.first?.size == 2048)
        #expect(page.files.first?.modified == Date(timeIntervalSince1970: 1_772_357_400))
        #expect(page.files.last?.modified != nil)
        #expect(page.nextToken == "1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=")
    }

    // MARK: WebDAV

    @Test func webDAVFolderAddresses() {
        #expect(WebDAVConfiguration.folderURL(from: "dav.example.com/remote.php/dav/files/me/Parlo")?.absoluteString == "https://dav.example.com/remote.php/dav/files/me/Parlo/")
        #expect(WebDAVConfiguration.folderURL(from: "http://127.0.0.1:8767/backups/")?.absoluteString == "http://127.0.0.1:8767/backups/")
        #expect(WebDAVConfiguration.folderURL(from: "ftp://example.com") == nil)
        #expect(WebDAVConfiguration.folderURL(from: "  ") == nil)
    }

    @Test func parsesMultistatus() {
        let xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <d:multistatus xmlns:d="DAV:">
              <d:response>
                <d:href>/dav/Parlo%20Backups/</d:href>
                <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
              </d:response>
              <d:response>
                <d:href>/dav/Parlo%20Backups/Parlo-Backup-2026-03-01-0930.json</d:href>
                <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>1234</d:getcontentlength>
                <d:getlastmodified>Sun, 01 Mar 2026 09:30:00 GMT</d:getlastmodified></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
              </d:response>
              <d:response>
                <d:href>https://example.com/dav/Parlo%20Backups/My%20Notes.json</d:href>
                <d:propstat><d:prop><d:resourcetype/></d:prop></d:propstat>
              </d:response>
              <d:response>
                <d:href>/dav/Parlo%20Backups/old/</d:href>
                <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
              </d:response>
            </d:multistatus>
            """
        let folder = URL(string: "https://example.com/dav/Parlo%20Backups/")!
        let files = WebDAVClient.files(inMultistatus: Data(xml.utf8), folder: folder)
        #expect(files.map(\.name) == ["My Notes.json", "Parlo-Backup-2026-03-01-0930.json"])
        #expect(files.last?.size == 1234)
        #expect(files.last?.modified == Date(timeIntervalSince1970: 1_772_357_400))
    }
}

/// Runs against `tools/mock_storage_server.py` when PARLO_STORAGE_TEST is set.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLO_STORAGE_TEST"] != nil), .serialized)
struct RemoteStorageIntegrationTests {
    func exercise(_ storage: some RemoteStorage) async throws {
        let names = (1...3).map { "Parlo-Backup-2026-03-0\($0)-0900.json" }
        for name in names {
            try await storage.upload(Data(#"{"name": "\#(name)"}"#.utf8), name: name)
        }
        let listed = try await storage.list().map(\.name)
        #expect(Set(names).isSubset(of: Set(listed)))
        let data = try await storage.download(name: names[1])
        #expect(String(decoding: data, as: UTF8.self).contains(names[1]))
        for name in names {
            try await storage.delete(name: name)
        }
        #expect(Set(try await storage.list().map(\.name)).isDisjoint(with: names))
        await #expect(throws: RemoteStorageError.notFound) { try await storage.download(name: names[0]) }
    }

    @Test func webDAV() async throws {
        let configuration = WebDAVConfiguration(folderURL: URL(string: "http://127.0.0.1:8767/backups/")!, username: "parlo", password: "test-pass")
        try await exercise(WebDAVClient(configuration: configuration))
    }

    @Test func webDAVWrongPassword() async throws {
        let configuration = WebDAVConfiguration(folderURL: URL(string: "http://127.0.0.1:8767/backups/")!, username: "parlo", password: "nope")
        await #expect(throws: RemoteStorageError.unauthorized) { try await WebDAVClient(configuration: configuration).list() }
    }

    func s3(secret: String = "test-secret") -> S3Configuration {
        S3Configuration(endpoint: URL(string: "http://127.0.0.1:8768")!, region: "us-east-1", bucket: "parlo-backups", prefix: "phone/", accessKeyID: "TESTKEY", secretAccessKey: secret, usesPathStyle: true)
    }

    @Test func s3() async throws {
        try await exercise(S3Client(configuration: s3()))
    }

    @Test func s3WrongSecret() async throws {
        await #expect(throws: RemoteStorageError.unauthorized) { try await S3Client(configuration: s3(secret: "nope")).list() }
    }
}
