import Foundation
import JavaScriptCore

/// What running a script produced.
public struct JavaScriptResult: Sendable, Equatable {
    /// What the script printed with `console.log` and friends.
    public var output: String
    /// The value of the last expression, or what a returned promise resolved to.
    public var value: String?
    /// The uncaught error, if the script threw.
    public var error: String?

    /// The result as text for a model.
    public var summary: String {
        var parts: [String] = []
        if !output.isEmpty { parts.append(output) }
        if let value { parts.append("Result: \(value)") }
        if let error { parts.append("Error: \(error)") }
        return parts.isEmpty ? "The script finished without output." : parts.joined(separator: "\n")
    }
}

public enum JavaScriptError: LocalizedError {
    case timedOut(Duration)

    public var errorDescription: String? {
        switch self {
        case let .timedOut(limit): "The script didn’t finish within \(limit.components.seconds) seconds."
        }
    }
}

/// Runs JavaScript with JavaScriptCore. Scripts get `console`, `setTimeout`
/// and, when a workspace is given, a `workspace` object to read and write
/// its files. There is no network or other system access.
public enum JavaScriptRunner {
    static let outputLimit = 20_000

    public static func run(_ code: String, workspace: WorkspaceFileSystem? = nil, timeout: Duration = .seconds(15)) async throws -> JavaScriptResult {
        let box = ResultBox()
        return try await withCheckedThrowingContinuation { continuation in
            box.continuation = continuation
            // JavaScriptCore can't interrupt a script, so it runs on its own
            // thread; one that never ends is abandoned after the timeout.
            let thread = Thread {
                let result = execute(code, workspace: workspace, deadline: .now + timeout)
                box.finish(.success(result))
            }
            thread.stackSize = 8 << 20
            thread.start()
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1_000) + 200)) {
                box.finish(.failure(JavaScriptError.timedOut(timeout)))
            }
        }
    }

    /// Resumes the continuation once, from whichever finishes first.
    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        var continuation: CheckedContinuation<JavaScriptResult, any Error>?

        func finish(_ result: Result<JavaScriptResult, any Error>) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(with: result)
        }
    }

    private static func execute(_ code: String, workspace: WorkspaceFileSystem?, deadline: ContinuousClock.Instant) -> JavaScriptResult {
        guard let context = JSContext() else { return JavaScriptResult(output: "", value: nil, error: "JavaScript is not available.") }
        var output = ""
        var uncaught: String?
        context.exceptionHandler = { _, exception in
            if uncaught == nil { uncaught = describeError(exception) }
        }

        let log: @convention(block) () -> Void = {
            let arguments = JSContext.currentArguments() as? [JSValue] ?? []
            let line = arguments.map { describe($0, quoteStrings: false) }.joined(separator: " ")
            if output.count < outputLimit {
                output += (output.isEmpty ? "" : "\n") + line
            }
        }
        let console = JSValue(newObjectIn: context)!
        for name in ["log", "info", "warn", "error", "debug"] {
            console.setObject(log, forKeyedSubscript: name as NSString)
        }
        context.setObject(console, forKeyedSubscript: "console" as NSString)

        // Timers run after the script, earliest first.
        var timers: [(due: Double, order: Int, callback: JSValue)] = []
        var timerCount = 0
        let setTimeout: @convention(block) (JSValue, JSValue) -> Int = { callback, delay in
            timerCount += 1
            let milliseconds = delay.isNumber ? delay.toDouble() : 0
            timers.append((milliseconds, timerCount, callback))
            return timerCount
        }
        context.setObject(setTimeout, forKeyedSubscript: "setTimeout" as NSString)

        if let workspace {
            context.setObject(workspaceObject(workspace, in: context), forKeyedSubscript: "workspace" as NSString)
        }

        let value = context.evaluateScript(code)
        var finalValue: String?
        if let value, uncaught == nil {
            if value.isObject, value.forProperty("then")?.isObject == true {
                let fulfilled: @convention(block) (JSValue) -> Void = { result in
                    if !result.isUndefined { finalValue = describe(result, quoteStrings: true) }
                }
                let rejected: @convention(block) (JSValue) -> Void = { reason in
                    uncaught = describeError(reason)
                }
                value.invokeMethod("then", withArguments: [JSValue(object: fulfilled, in: context)!, JSValue(object: rejected, in: context)!])
            } else if !value.isUndefined {
                finalValue = describe(value, quoteStrings: true)
            }
        }

        while !timers.isEmpty, uncaught == nil, ContinuousClock.now < deadline {
            timers.sort { ($0.due, $0.order) < ($1.due, $1.order) }
            let timer = timers.removeFirst()
            timer.callback.call(withArguments: [])
        }

        if output.count > outputLimit {
            output = String(output.prefix(outputLimit)) + "\n[Output truncated]"
        }
        return JavaScriptResult(output: output, value: finalValue, error: uncaught)
    }

    private static func workspaceObject(_ workspace: WorkspaceFileSystem, in context: JSContext) -> JSValue {
        func attempt<T>(_ body: () throws -> T) -> T? {
            do {
                return try body()
            } catch {
                JSContext.current()?.exception = JSValue(newErrorFromMessage: error.localizedDescription, in: JSContext.current())
                return nil
            }
        }
        let read: @convention(block) (String) -> Any = { path in
            attempt { try workspace.readText(path) } ?? NSNull()
        }
        let write: @convention(block) (String, String) -> Void = { path, text in
            _ = attempt { try workspace.write(path, content: text) }
        }
        let list: @convention(block) (JSValue) -> Any = { path in
            let folder = path.isString ? path.toString() ?? "" : ""
            return attempt { () -> [String] in
                let url = try workspace.url(for: folder)
                return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                    .map { workspace.isDirectory($0) ? $0.lastPathComponent + "/" : $0.lastPathComponent }
                    .sorted()
            } ?? NSNull()
        }
        let object = JSValue(newObjectIn: context)!
        object.setObject(read, forKeyedSubscript: "readFile" as NSString)
        object.setObject(write, forKeyedSubscript: "writeFile" as NSString)
        object.setObject(list, forKeyedSubscript: "listFiles" as NSString)
        return object
    }

    /// Text for a value: strings as they are (or quoted), objects as JSON.
    static func describe(_ value: JSValue, quoteStrings: Bool) -> String {
        if value.isString { return quoteStrings ? (stringify(value) ?? value.toString()) : value.toString() }
        if value.isUndefined { return "undefined" }
        if value.isNull { return "null" }
        if value.isObject, value.forProperty("stack")?.isString == true, value.forProperty("message")?.isString == true {
            return describeError(value)
        }
        if value.isObject {
            let isFunction = value.context.objectForKeyedSubscript("Function").map { value.isInstance(of: $0) } ?? false
            if !isFunction, let json = stringify(value) { return json }
        }
        return value.toString() ?? ""
    }

    private static func stringify(_ value: JSValue) -> String? {
        guard let json = value.context.objectForKeyedSubscript("JSON"),
              let result = json.invokeMethod("stringify", withArguments: [value]), result.isString
        else { return nil }
        return result.toString()
    }

    private static func describeError(_ value: JSValue?) -> String {
        guard let value else { return "Unknown error" }
        if let name = value.forProperty("name"), name.isString, let message = value.forProperty("message"), message.isString {
            return "\(name.toString() ?? ""): \(message.toString() ?? "")"
        }
        return value.toString() ?? "Unknown error"
    }
}
