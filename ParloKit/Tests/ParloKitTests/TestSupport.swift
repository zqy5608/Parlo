import Foundation
@testable import ParloKit

/// Runs a whole recorded event stream through a protocol's decoder and
/// collects the events, the way `HTTPModelClient` does.
func decodeStream<Wire: WireProtocol>(_ wire: Wire.Type, _ text: String) throws -> [StreamEvent] {
    var decoder = Wire.makeDecoder()
    var events: [StreamEvent] = []
    for event in ServerSentEventParser.events(in: text) {
        let step = try decoder.decode(event)
        events += step.events
        if step.isDone { return events + decoder.finish() }
    }
    return events + decoder.finish()
}

/// The JSON body of a request, parsed.
func jsonBody(_ request: URLRequest) throws -> JSONValue {
    try JSONValue(parsing: String(decoding: request.httpBody ?? Data(), as: UTF8.self))
}

let testEndpoint = ProviderEndpoint(baseURL: URL(string: "https://api.example.com/v1")!, apiKey: "sk-test")

/// A valid 1×1 PNG, as model APIs return generated images.
let tinyPNGBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg=="
let tinyPNG = Data(base64Encoded: tinyPNGBase64)!
