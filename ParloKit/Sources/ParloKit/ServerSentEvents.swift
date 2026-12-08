/// Splits a byte stream into lines, accepting LF, CRLF and CR terminators.
///
/// Used instead of `AsyncBytes.lines`, which drops the empty lines that
/// separate server-sent events.
public struct LineSplitter: Sendable {
    private var buffer: [UInt8] = []
    private var lastWasCarriageReturn = false

    public init() {}

    /// Adds one byte and returns a line when the byte completes one.
    public mutating func push(_ byte: UInt8) -> String? {
        switch byte {
        case 0x0A: // LF
            if lastWasCarriageReturn {
                lastWasCarriageReturn = false
                return nil
            }
            return takeLine()
        case 0x0D: // CR
            lastWasCarriageReturn = true
            return takeLine()
        default:
            lastWasCarriageReturn = false
            buffer.append(byte)
            return nil
        }
    }

    /// Returns the unterminated last line, if any.
    public mutating func flush() -> String? {
        lastWasCarriageReturn = false
        return buffer.isEmpty ? nil : takeLine()
    }

    private mutating func takeLine() -> String {
        defer { buffer.removeAll(keepingCapacity: true) }
        return String(decoding: buffer, as: UTF8.self)
    }
}

public struct ServerSentEvent: Sendable, Equatable {
    public var event: String?
    public var data: String

    public init(event: String? = nil, data: String) {
        self.event = event
        self.data = data
    }
}

/// Assembles server-sent events from lines, following the `text/event-stream`
/// format: `data` lines accumulate until a blank line dispatches the event.
public struct ServerSentEventParser: Sendable {
    private var eventType: String?
    private var dataLines: [String] = []

    public init() {}

    public mutating func feed(line: String) -> ServerSentEvent? {
        if line.isEmpty { return dispatch() }
        if line.hasPrefix(":") { return nil } // comment, often a keep-alive

        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = line[...]
            value = ""
        }

        switch field {
        case "data": dataLines.append(String(value))
        case "event": eventType = String(value)
        default: break // `id` and `retry` are not needed for model streams
        }
        return nil
    }

    /// Dispatches a final event that was not followed by a blank line.
    public mutating func finish() -> ServerSentEvent? {
        dispatch()
    }

    private mutating func dispatch() -> ServerSentEvent? {
        defer {
            eventType = nil
            dataLines.removeAll(keepingCapacity: true)
        }
        guard !dataLines.isEmpty else { return nil }
        return ServerSentEvent(event: eventType, data: dataLines.joined(separator: "\n"))
    }
}

extension ServerSentEventParser {
    /// Parses a complete event stream held in memory.
    public static func events(in text: String) -> [ServerSentEvent] {
        var splitter = LineSplitter()
        var parser = ServerSentEventParser()
        var events: [ServerSentEvent] = []
        for byte in text.utf8 {
            if let line = splitter.push(byte), let event = parser.feed(line: line) {
                events.append(event)
            }
        }
        if let line = splitter.flush(), let event = parser.feed(line: line) {
            events.append(event)
        }
        if let event = parser.finish() {
            events.append(event)
        }
        return events
    }
}
