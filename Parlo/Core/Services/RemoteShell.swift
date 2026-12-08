import Foundation
import ParloKit

/// The person's own computer or server that models may run commands on over
/// SSH. The password and private key live in the Keychain.
enum RemoteShell {
    static let enabledKey = "remoteShell.enabled"
    static let hostKey = "remoteShell.host"
    static let portKey = "remoteShell.port"
    static let usernameKey = "remoteShell.username"
    /// The server key accepted on first connection, in OpenSSH form.
    static let knownHostKeyKey = "remoteShell.knownHostKey"
    static let passwordAccount = "remoteShell.password"
    static let privateKeyAccount = "remoteShell.privateKey"

    private static var defaults: UserDefaults { .standard }

    static var host: String { defaults.string(forKey: hostKey)?.trimmingCharacters(in: .whitespaces) ?? "" }
    static var username: String { defaults.string(forKey: usernameKey)?.trimmingCharacters(in: .whitespaces) ?? "" }
    static var port: Int {
        let port = defaults.integer(forKey: portKey)
        return port > 0 ? port : 22
    }

    static var isConfigured: Bool {
        defaults.bool(forKey: enabledKey) && !host.isEmpty && !username.isEmpty
    }

    static func configuration() throws -> SSHConfiguration {
        SSHConfiguration(
            host: host,
            port: port,
            username: username,
            password: try KeychainStore.value(for: passwordAccount) ?? "",
            privateKey: try KeychainStore.value(for: privateKeyAccount) ?? "",
            knownHostKey: defaults.string(forKey: knownHostKeyKey) ?? ""
        )
    }

    /// Runs a command, saving the server's key the first time.
    static func run(_ command: String, timeout: Duration = .seconds(60)) async throws -> SSHCommandResult {
        let configuration = try configuration()
        let result = try await SSHCommandRunner.run(command, configuration: configuration, timeout: timeout)
        if configuration.knownHostKey.isEmpty, !result.hostKey.isEmpty {
            defaults.set(result.hostKey, forKey: knownHostKeyKey)
        }
        return result
    }
}

struct RunRemoteCommandTool: ChatTool {
    static let name = "run_remote_command"
    let needsApproval = true

    var definition: ToolDefinition {
        ToolDefinition(
            name: Self.name,
            description: """
                Runs a shell command on the person's own computer or server (\(RemoteShell.username)@\(RemoteShell.host)) over SSH \
                and returns its output and exit status. The person approves each command. Commands run without a terminal, \
                in the login user's home folder; keep them non-interactive. They stop after the timeout.
                """,
            parameters: ToolSchema.object([
                "command": ToolSchema.string("The command line to run."),
                "timeout_seconds": ToolSchema.integer("How long to wait, 1 to 600. Default 60."),
            ], required: ["command"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let command = try arguments.string("command")
        let seconds = min(max(arguments.int("timeout_seconds") ?? 60, 1), 600)
        return try await RemoteShell.run(command, timeout: .seconds(seconds)).summary
    }
}
