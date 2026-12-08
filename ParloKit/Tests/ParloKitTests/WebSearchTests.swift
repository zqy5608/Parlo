import Foundation
import Testing
@testable import ParloKit

private func body(of request: URLRequest) throws -> JSONValue {
    try JSONValue(parsing: String(decoding: request.httpBody ?? Data(), as: UTF8.self))
}

struct WebSearchRequestTests {
    @Test func buildsTavilyRequest() throws {
        let request = try WebSearchClient(service: .tavily, apiKey: " tvly-key ", baseURL: nil).request(for: "swift testing", count: 3)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.tavily.com/search")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tvly-key")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(try body(of: request) == ["query": "swift testing", "max_results": 3, "search_depth": "basic"])
    }

    @Test func buildsBraveRequest() throws {
        let request = try WebSearchClient(service: .brave, apiKey: "brave-key", baseURL: nil).request(for: "c++ & rust 你好", count: 5)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.search.brave.com/res/v1/web/search?q=c%2B%2B%20%26%20rust%20%E4%BD%A0%E5%A5%BD&count=5")
        #expect(request.value(forHTTPHeaderField: "X-Subscription-Token") == "brave-key")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.httpBody == nil)
    }

    @Test func buildsExaRequest() throws {
        let request = try WebSearchClient(service: .exa, apiKey: "exa-key", baseURL: nil).request(for: "llm agents", count: 4)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.exa.ai/search")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "exa-key")
        #expect(try body(of: request) == ["query": "llm agents", "numResults": 4, "contents": ["text": ["maxCharacters": 1000]]])
    }

    @Test(arguments: [
        "https://search.example.org",
        "https://search.example.org/",
        "https://search.example.org/search",
        "https://search.example.org/search/",
    ])
    func buildsSearXNGRequest(base: String) throws {
        let request = try WebSearchClient(service: .searxng, apiKey: "", baseURL: URL(string: base)).request(for: "a+b", count: 5)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://search.example.org/search?q=a%2Bb&format=json")
    }

    @Test func keepsSearXNGPathPrefix() throws {
        let request = try WebSearchClient(service: .searxng, apiKey: "", baseURL: URL(string: "http://10.0.0.2:8080/searx")).request(for: "x", count: 5)
        #expect(request.url?.absoluteString == "http://10.0.0.2:8080/searx/search?q=x&format=json")
    }

    @Test func requiresKeyOrBaseURL() {
        #expect(throws: ProviderError.unavailable("Tavily needs an API key.")) {
            try WebSearchClient(service: .tavily, apiKey: "  ", baseURL: nil).request(for: "x", count: 5)
        }
        #expect(throws: ProviderError.self) {
            try WebSearchClient(service: .searxng, apiKey: "", baseURL: nil).request(for: "x", count: 5)
        }
        #expect(throws: ProviderError.self) {
            try WebSearchClient(service: .searxng, apiKey: "", baseURL: URL(string: "ftp://example.org")).request(for: "x", count: 5)
        }
        #expect(WebSearchService.allCases.filter(\.needsAPIKey) == [.tavily, .brave, .exa])
        #expect(WebSearchService.allCases.filter(\.needsBaseURL) == [.searxng])
    }
}

struct WebSearchParsingTests {
    @Test func parsesTavily() throws {
        let data = Data(#"{"query":"q","results":[{"title":"Swift","url":"https://swift.org","content":"The  Swift\nlanguage","score":0.9},{"title":"No URL"}]}"#.utf8)
        #expect(try WebSearchClient.results(from: data, service: .tavily) == [
            WebSearchResult(title: "Swift", url: "https://swift.org", snippet: "The Swift language"),
        ])
    }

    @Test func parsesBraveAndStripsMarkup() throws {
        let data = Data(#"{"type":"search","web":{"results":[{"title":"<strong>Swift</strong> Testing","url":"https://developer.apple.com/xcode/swift-testing/","description":"Use <strong>Swift</strong> Testing&#x27;s macros &amp; traits."}]}}"#.utf8)
        #expect(try WebSearchClient.results(from: data, service: .brave) == [
            WebSearchResult(title: "Swift Testing", url: "https://developer.apple.com/xcode/swift-testing/", snippet: "Use Swift Testing's macros & traits."),
        ])
        #expect(try WebSearchClient.results(from: Data(#"{"type":"search","query":{"original":"zzz"}}"#.utf8), service: .brave).isEmpty)
    }

    @Test func parsesExaWithMissingTitle() throws {
        let data = Data(#"{"results":[{"title":null,"url":"https://exa.ai/a","text":"Body text"},{"title":"B","url":"https://exa.ai/b","text":"More"}]}"#.utf8)
        #expect(try WebSearchClient.results(from: data, service: .exa) == [
            WebSearchResult(title: "https://exa.ai/a", url: "https://exa.ai/a", snippet: "Body text"),
            WebSearchResult(title: "B", url: "https://exa.ai/b", snippet: "More"),
        ])
    }

    @Test func parsesSearXNG() throws {
        let data = Data(#"{"query":"q","number_of_results":0,"results":[{"title":"One","url":"https://one.example","content":"First","engine":"duckduckgo"},{"title":"Two","url":"https://two.example"}]}"#.utf8)
        #expect(try WebSearchClient.results(from: data, service: .searxng) == [
            WebSearchResult(title: "One", url: "https://one.example", snippet: "First"),
            WebSearchResult(title: "Two", url: "https://two.example", snippet: ""),
        ])
    }

    @Test func trimsLongSnippets() throws {
        let long = String(repeating: "word ", count: 300)
        let data = Data(JSONValue.object(["results": [["title": "T", "url": "https://x.example", "content": .string(long)]]]).jsonString.utf8)
        let snippet = try #require(try WebSearchClient.results(from: data, service: .tavily).first?.snippet)
        #expect(snippet.count == 600)
        #expect(snippet.hasSuffix("word…"))
    }

    @Test func rejectsUnexpectedShape() {
        #expect(throws: ProviderError.invalidResponse) {
            try WebSearchClient.results(from: Data(#"{"answer":"none"}"#.utf8), service: .tavily)
        }
        #expect(throws: ProviderError.invalidResponse) {
            try WebSearchClient.results(from: Data("<html>".utf8), service: .exa)
        }
    }

    @Test func readsErrorMessages() {
        #expect(WebSearchClient.errorMessage(in: Data(#"{"type":"ErrorResponse","error":{"code":"SUBSCRIPTION_TOKEN_INVALID","detail":"The provided subscription token is invalid."}}"#.utf8)) == "The provided subscription token is invalid.")
        #expect(WebSearchClient.errorMessage(in: Data(#"{"detail":{"error":"Unauthorized: missing or invalid API key."}}"#.utf8)) == "Unauthorized: missing or invalid API key.")
        #expect(WebSearchClient.errorMessage(in: Data(#"{"error":"Invalid API key"}"#.utf8)) == "Invalid API key")
    }

    @Test func searchReportsHTTPErrorsAndLimitsCount() async throws {
        let (failing, failingHost) = ScriptedURLProtocol.session { _, _ in
            .init(status: 429, headers: ["Content-Type": "application/json"], body: #"{"error":"Rate limit exceeded"}"#)
        }
        await #expect(throws: ProviderError.http(status: 429, message: "Rate limit exceeded")) {
            try await WebSearchClient(service: .searxng, apiKey: "", baseURL: URL(string: "https://\(failingHost)"), session: failing).search("x")
        }

        let results = (1...8).map { JSONValue.object(["title": .string("R\($0)"), "url": .string("https://r\($0).example")]) }
        let (session, host) = ScriptedURLProtocol.session { _, _ in .json(["results": .array(results)]) }
        let found = try await WebSearchClient(service: .searxng, apiKey: "", baseURL: URL(string: "https://\(host)"), session: session).search("x", count: 3)
        #expect(found.map(\.title) == ["R1", "R2", "R3"])
        #expect(ScriptedURLProtocol.requests(host: host).first?.request.url?.absoluteString == "https://\(host)/search?q=x&format=json")
    }
}

struct WebPageReaderTests {
    @Test func extractsTitleAndText() {
        let html = """
        <!DOCTYPE html>
        <html><head>
          <meta charset="utf-8"><title> Tea &amp; Trains | Blog </title>
          <style>body { color: red; }</style>
          <script>var x = "<p>not text</p>";</script>
        </head>
        <body>
          <nav><a href="/">Home</a></nav>
          <!-- a comment <p>hidden</p> -->
          <h1>Hangzhou</h1>
          <p>West Lake is
             lovely&nbsp;in <b>spring</b>&hellip; Tickets cost &lt;&#36;5&gt; &#x1F375;</p>
          <script type="text/javascript">document.write("<p>gone</p>")</script>
          <noscript>Enable JavaScript</noscript>
          <ul>
            <li>Longjing</li>
            <li>Lingyin</li>
          </ul>
          <p>Line one<br>Line two</p>
          <svg><text>icon</text></svg>
          <table><tr><td>Day</td><td>Plan</td></tr><tr><td>Sat</td><td>Lake</td></tr></table>
          <p title="a > b">5 < 6 and 7 > 3</p>
        </body></html>
        """
        let page = WebPageReader.text(fromHTML: html)
        #expect(page.title == "Tea & Trains | Blog")
        #expect(page.text == """
        Home

        Hangzhou

        West Lake is lovely in spring… Tickets cost <$5> 🍵

        Longjing
        Lingyin

        Line one
        Line two

        Day Plan
        Sat Lake

        5 < 6 and 7 > 3
        """)
    }

    @Test func keepsPreformattedLines() {
        let page = WebPageReader.text(fromHTML: "<p>Code:</p><pre>let a = 1\nlet b = 2</pre><p>Done</p>")
        #expect(page.title == "")
        #expect(page.text == "Code:\n\nlet a = 1\nlet b = 2\n\nDone")
    }

    @Test func handlesUnclosedHeadAndUnknownEntities() {
        let page = WebPageReader.text(fromHTML: "<HEAD><TITLE>Old page</TITLE><BODY><P>Fish &chips; &amp; more &#0; &#xZZ;</P>")
        #expect(page.title == "Old page")
        #expect(page.text == "Fish &chips; & more \u{FFFD} &#xZZ;")
    }

    @Test func readsHTMLPage() async throws {
        let (session, host) = ScriptedURLProtocol.session { _, _ in
            .init(status: 200, headers: ["Content-Type": "text/html; charset=utf-8"], body: "<title>Hi</title><p>\(String(repeating: "a", count: 50))</p>")
        }
        let page = try await WebPageReader.read(URL(string: "https://\(host)/post")!, session: session, limit: 10)
        #expect(page.title == "Hi")
        #expect(page.text == "aaaaaaaaaa…")
    }

    @Test func sniffsUntypedHTML() async throws {
        let (session, host) = ScriptedURLProtocol.session { _, _ in
            .init(status: 200, body: "<!DOCTYPE html><html><title>Untyped</title><p>Body</p></html>")
        }
        let page = try await WebPageReader.read(URL(string: "https://\(host)/")!, session: session)
        #expect(page.title == "Untyped")
        #expect(page.text == "Body")
    }

    @Test func readsPlainTextAsIs() async throws {
        let (session, host) = ScriptedURLProtocol.session { _, _ in
            .init(status: 200, headers: ["Content-Type": "text/plain"], body: "  <b>raw</b>\n\nnotes  ")
        }
        let page = try await WebPageReader.read(URL(string: "https://\(host)/files/notes.txt")!, session: session)
        #expect(page.title == "notes.txt")
        #expect(page.text == "<b>raw</b>\n\nnotes")
    }

    @Test func decodesDeclaredCharset() async throws {
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let html = Data("<html><head><meta charset=\"gb18030\"><title>你好</title></head><body><p>世界</p></body></html>".data(using: gbk)!)
        let (session, host) = ScriptedURLProtocol.session { _, _ in
            var reply = ScriptedURLProtocol.Reply(status: 200, headers: ["Content-Type": "text/html"])
            reply.body = html
            return reply
        }
        let page = try await WebPageReader.read(URL(string: "https://\(host)/")!, session: session)
        #expect(page.title == "你好")
        #expect(page.text == "世界")
    }

    @Test func refusesOtherSchemesAndBinaryPages() async throws {
        await #expect(throws: URLError.self) {
            try await WebPageReader.read(URL(fileURLWithPath: "/etc/hosts"))
        }
        let (session, host) = ScriptedURLProtocol.session { _, _ in
            .init(status: 200, headers: ["Content-Type": "application/pdf"], body: "%PDF-1.7")
        }
        await #expect(throws: ProviderError.unavailable("The page is not text (application/pdf).")) {
            try await WebPageReader.read(URL(string: "https://\(host)/a.pdf")!, session: session)
        }
        let (binary, binaryHost) = ScriptedURLProtocol.session { _, _ in
            var reply = ScriptedURLProtocol.Reply(status: 200, headers: ["Content-Type": "application/octet-stream"])
            reply.body = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01])
            return reply
        }
        await #expect(throws: ProviderError.unavailable("The page is not text.")) {
            try await WebPageReader.read(URL(string: "https://\(binaryHost)/file")!, session: binary)
        }
        let (missing, missingHost) = ScriptedURLProtocol.session { _, _ in .init(status: 404) }
        await #expect(throws: ProviderError.http(status: 404, message: nil)) {
            try await WebPageReader.read(URL(string: "https://\(missingHost)/gone")!, session: missing)
        }
    }
}
