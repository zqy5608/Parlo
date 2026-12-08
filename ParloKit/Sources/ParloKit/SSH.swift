import Crypto
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// Where and how to log in for remote commands.
public struct SSHConfiguration: Sendable, Equatable {
    public var host: String
    public var port: Int
    public var username: String
    public var password: String
    /// An unencrypted OpenSSH private key (Ed25519 or ECDSA), or empty.
    public var privateKey: String
    /// The server's key accepted before, in OpenSSH form. Empty trusts the
    /// first key the server shows; the result reports it to be saved.
    public var knownHostKey: String

    public init(host: String, port: Int = 22, username: String, password: String = "", privateKey: String = "", knownHostKey: String = "") {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.privateKey = privateKey
        self.knownHostKey = knownHostKey
    }
}

public struct SSHCommandResult: Sendable, Equatable {
    public var stdout: String
    public var stderr: String
    public var exitStatus: Int?
    /// The key the server showed, in OpenSSH form.
    public var hostKey: String

    /// The result as text for a model.
    public var summary: String {
        var parts: [String] = []
        if !stdout.isEmpty { parts.append(stdout) }
        if !stderr.isEmpty { parts.append("[stderr]\n" + stderr) }
        parts.append("[exit status \(exitStatus.map(String.init) ?? "unknown")]")
        return parts.joined(separator: "\n")
    }
}

public enum SSHError: LocalizedError, Equatable {
    case hostKeyChanged
    case authenticationFailed
    case unsupportedKey(String)
    case encryptedKey
    case invalidKey
    case timedOut
    case connectionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .hostKeyChanged:
            "The server’s key is different from the one saved for it. If the server was reinstalled, forget the saved key in Settings; otherwise someone may be intercepting the connection."
        case .authenticationFailed: "The server didn’t accept the user name, password or key."
        case let .unsupportedKey(type): "\(type) keys aren’t supported. Use an Ed25519 or ECDSA key."
        case .encryptedKey: "The private key is protected with a passphrase. Use a key without one, or generate a key in Parlo."
        case .invalidKey: "The private key couldn’t be read. Paste the whole key, including its BEGIN and END lines."
        case .timedOut: "The server didn’t answer in time."
        case let .connectionFailed(reason): "Couldn’t connect: \(reason)"
        }
    }
}

/// Runs one command over SSH and collects its output.
public enum SSHCommandRunner {
    static let outputLimit = 60_000

    public static func run(_ command: String, configuration: SSHConfiguration, timeout: Duration = .seconds(60)) async throws -> SSHCommandResult {
        let key = configuration.privateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil : try SSHKeys.privateKey(fromOpenSSH: configuration.privateKey)
        let state = ConnectionState(knownHostKey: configuration.knownHostKey)
        let username = configuration.username
        let password = configuration.password

        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(.seconds(10))
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let ssh = NIOSSHHandler(
                        role: .client(.init(
                            userAuthDelegate: LoginDelegate(username: username, password: password, key: key, state: state),
                            serverAuthDelegate: HostKeyDelegate(state: state)
                        )),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    try channel.pipeline.syncOperations.addHandler(ssh)
                    try channel.pipeline.syncOperations.addHandler(CloseOnErrorHandler())
                }
            }

        let channel: any Channel
        do {
            channel = try await bootstrap.connect(host: configuration.host, port: configuration.port).get()
        } catch {
            throw SSHError.connectionFailed(String(describing: error))
        }

        do {
            let output = try await withThrowingTaskGroup(of: CommandOutput.self) { group in
                group.addTask { try await execute(command, on: channel) }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw SSHError.timedOut
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            try? await channel.close()
            return SSHCommandResult(
                stdout: output.stdout,
                stderr: output.stderr,
                exitStatus: output.exitStatus,
                hostKey: state.receivedHostKey ?? ""
            )
        } catch {
            try? await channel.close()
            if state.hostKeyRejected { throw SSHError.hostKeyChanged }
            if state.loginRejected { throw SSHError.authenticationFailed }
            if let error = error as? SSHError { throw error }
            throw SSHError.connectionFailed(String(describing: error))
        }
    }

    private static func execute(_ command: String, on channel: any Channel) async throws -> CommandOutput {
        let outputPromise = channel.eventLoop.makePromise(of: CommandOutput.self)
        let childPromise = channel.eventLoop.makePromise(of: (any Channel).self)
        try await channel.eventLoop.submit {
            let ssh = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
            ssh.createChannel(childPromise, channelType: .session) { child, _ in
                child.eventLoop.makeCompletedFuture {
                    try child.pipeline.syncOperations.addHandler(CommandHandler(command: command, promise: outputPromise))
                }
            }
        }.get()
        do {
            _ = try await childPromise.futureResult.get()
        } catch {
            outputPromise.fail(error)
            throw error
        }
        return try await outputPromise.futureResult.get()
    }

    struct CommandOutput: Sendable {
        var stdout: String
        var stderr: String
        var exitStatus: Int?
    }

    /// What the delegates learned while connecting.
    final class ConnectionState: @unchecked Sendable {
        private let lock = NSLock()
        let knownHostKey: String
        private var _receivedHostKey: String?
        private var _hostKeyRejected = false
        private var _loginRejected = false

        init(knownHostKey: String) {
            self.knownHostKey = knownHostKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var receivedHostKey: String? { lock.withLock { _receivedHostKey } }
        var hostKeyRejected: Bool { lock.withLock { _hostKeyRejected } }
        var loginRejected: Bool { lock.withLock { _loginRejected } }

        /// Records the server's key; false when it differs from the saved one.
        func accept(hostKey: String) -> Bool {
            lock.withLock {
                _receivedHostKey = hostKey
                let matches = knownHostKey.isEmpty || SSHKeys.sameKey(knownHostKey, hostKey)
                if !matches { _hostKeyRejected = true }
                return matches
            }
        }

        func rejectLogin() { lock.withLock { _loginRejected = true } }
    }

    final class HostKeyDelegate: NIOSSHClientServerAuthenticationDelegate {
        let state: ConnectionState
        init(state: ConnectionState) { self.state = state }

        func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
            if state.accept(hostKey: String(openSSHPublicKey: hostKey)) {
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(SSHError.hostKeyChanged)
            }
        }
    }

    /// Offers the key first, then the password, each once.
    final class LoginDelegate: NIOSSHClientUserAuthenticationDelegate {
        let username: String
        var password: String?
        var key: NIOSSHPrivateKey?
        let state: ConnectionState

        init(username: String, password: String, key: NIOSSHPrivateKey?, state: ConnectionState) {
            self.username = username
            self.password = password.isEmpty ? nil : password
            self.key = key
            self.state = state
        }

        func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods, nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
            if let key, availableMethods.contains(.publicKey) {
                self.key = nil
                nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(username: username, serviceName: "", offer: .privateKey(.init(privateKey: key))))
            } else if let password, availableMethods.contains(.password) {
                self.password = nil
                nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(username: username, serviceName: "", offer: .password(.init(password: password))))
            } else {
                state.rejectLogin()
                nextChallengePromise.fail(SSHError.authenticationFailed)
            }
        }
    }

    final class CloseOnErrorHandler: ChannelInboundHandler {
        typealias InboundIn = Any

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            context.close(promise: nil)
        }
    }

    /// Sends the command once the session opens and gathers what comes back.
    final class CommandHandler: ChannelDuplexHandler {
        typealias InboundIn = SSHChannelData
        typealias InboundOut = ByteBuffer
        typealias OutboundIn = ByteBuffer
        typealias OutboundOut = SSHChannelData

        let command: String
        var promise: EventLoopPromise<CommandOutput>?
        var stdout = ByteBuffer()
        var stderr = ByteBuffer()
        var exitStatus: Int?

        init(command: String, promise: EventLoopPromise<CommandOutput>) {
            self.command = command
            self.promise = promise
        }

        func handlerAdded(context: ChannelHandlerContext) {
            context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { _ in }
        }

        func channelActive(context: ChannelHandlerContext) {
            let request = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: false)
            context.triggerUserOutboundEvent(request, promise: nil)
            // Nothing to send on standard input.
            context.close(mode: .output, promise: nil)
            context.fireChannelActive()
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let message = unwrapInboundIn(data)
            guard case var .byteBuffer(bytes) = message.data else { return }
            switch message.type {
            case .channel where stdout.readableBytes < SSHCommandRunner.outputLimit: stdout.writeBuffer(&bytes)
            case .stdErr where stderr.readableBytes < SSHCommandRunner.outputLimit: stderr.writeBuffer(&bytes)
            default: break
            }
        }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            if let status = event as? SSHChannelRequestEvent.ExitStatus {
                exitStatus = status.exitStatus
            } else if event as? ChannelEvent == .inputClosed {
                context.close(promise: nil)
            } else {
                context.fireUserInboundEventTriggered(event)
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            finish()
            context.fireChannelInactive()
        }

        func handlerRemoved(context: ChannelHandlerContext) {
            finish()
        }

        private func finish() {
            guard let promise else { return }
            self.promise = nil
            promise.succeed(CommandOutput(
                stdout: String(decoding: stdout.readableBytesView, as: UTF8.self),
                stderr: String(decoding: stderr.readableBytesView, as: UTF8.self),
                exitStatus: exitStatus
            ))
        }
    }
}

/// Reading, writing and making OpenSSH keys.
public enum SSHKeys {
    /// A new Ed25519 key: the private key as an OpenSSH file and the line
    /// to add to the server's `authorized_keys`.
    public static func generateEd25519(comment: String = "parlo") -> (privateKey: String, publicKey: String) {
        let key = Curve25519.Signing.PrivateKey()
        let publicBytes = Data(key.publicKey.rawRepresentation)
        let publicBlob = Data(sshString: Data("ssh-ed25519".utf8)) + Data(sshString: publicBytes)

        var privateSection = Data()
        let check = UInt32.random(in: .min ... .max)
        privateSection.appendUInt32(check)
        privateSection.appendUInt32(check)
        privateSection += Data(sshString: Data("ssh-ed25519".utf8))
        privateSection += Data(sshString: publicBytes)
        privateSection += Data(sshString: Data(key.rawRepresentation) + publicBytes)
        privateSection += Data(sshString: Data(comment.utf8))
        var padding: UInt8 = 1
        while privateSection.count % 8 != 0 {
            privateSection.append(padding)
            padding += 1
        }

        var file = Data("openssh-key-v1".utf8) + Data([0])
        file += Data(sshString: Data("none".utf8))
        file += Data(sshString: Data("none".utf8))
        file += Data(sshString: Data())
        file.appendUInt32(1)
        file += Data(sshString: publicBlob)
        file += Data(sshString: privateSection)

        let body = file.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
        let privateText = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(body)\n-----END OPENSSH PRIVATE KEY-----\n"
        let publicLine = "ssh-ed25519 \(publicBlob.base64EncodedString()) \(comment)"
        return (privateText, publicLine)
    }

    /// The `authorized_keys` line of a private key.
    public static func publicKeyLine(fromOpenSSH text: String, comment: String = "parlo") throws -> String {
        String(openSSHPublicKey: try privateKey(fromOpenSSH: text).publicKey) + " " + comment
    }

    /// Reads an unencrypted OpenSSH (`BEGIN OPENSSH PRIVATE KEY`) Ed25519 or
    /// ECDSA P-256 key, or a PEM (`BEGIN EC PRIVATE KEY`) P-256 key.
    public static func privateKey(fromOpenSSH text: String) throws -> NIOSSHPrivateKey {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("BEGIN EC PRIVATE KEY") || trimmed.contains("BEGIN PRIVATE KEY") {
            guard let key = try? P256.Signing.PrivateKey(pemRepresentation: trimmed) else { throw SSHError.invalidKey }
            return NIOSSHPrivateKey(p256Key: key)
        }
        if trimmed.contains("BEGIN RSA PRIVATE KEY") { throw SSHError.unsupportedKey("RSA") }
        guard trimmed.contains("BEGIN OPENSSH PRIVATE KEY") else { throw SSHError.invalidKey }
        let base64 = trimmed
            .components(separatedBy: "\n")
            .filter { !$0.hasPrefix("-----") }
            .joined()
            .filter { !$0.isWhitespace }
        guard let data = Data(base64Encoded: base64) else { throw SSHError.invalidKey }
        var reader = SSHReader(data)
        guard reader.readBytes(15) == Data("openssh-key-v1".utf8) + Data([0]) else { throw SSHError.invalidKey }
        let cipher = try reader.readString()
        _ = try reader.readString() // KDF name
        _ = try reader.readString() // KDF options
        guard String(decoding: cipher, as: UTF8.self) == "none" else { throw SSHError.encryptedKey }
        guard try reader.readUInt32() >= 1 else { throw SSHError.invalidKey }
        _ = try reader.readString() // public key
        var section = SSHReader(try reader.readString())
        guard try section.readUInt32() == section.readUInt32() else { throw SSHError.invalidKey }
        let type = String(decoding: try section.readString(), as: UTF8.self)
        switch type {
        case "ssh-ed25519":
            _ = try section.readString()
            let secret = try section.readString()
            guard secret.count == 64, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: secret.prefix(32)) else { throw SSHError.invalidKey }
            return NIOSSHPrivateKey(ed25519Key: key)
        case "ecdsa-sha2-nistp256":
            _ = try section.readString() // curve
            _ = try section.readString() // public point
            var scalar = try section.readString()
            while scalar.count > 32, scalar.first == 0 { scalar.removeFirst() }
            scalar = Data(repeating: 0, count: max(0, 32 - scalar.count)) + scalar
            guard let key = try? P256.Signing.PrivateKey(rawRepresentation: scalar) else { throw SSHError.invalidKey }
            return NIOSSHPrivateKey(p256Key: key)
        case "ssh-rsa": throw SSHError.unsupportedKey("RSA")
        default: throw SSHError.unsupportedKey(type)
        }
    }

    /// Whether two OpenSSH public keys are the same, ignoring comments.
    public static func sameKey(_ lhs: String, _ rhs: String) -> Bool {
        func core(_ text: String) -> String {
            text.split(separator: " ").prefix(2).joined(separator: " ")
        }
        return core(lhs) == core(rhs)
    }

    /// A short SHA-256 fingerprint of an OpenSSH public key, as `ssh-keygen -l` shows it.
    public static func fingerprint(of publicKey: String) -> String? {
        let parts = publicKey.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "SHA256:\(digest)"
    }
}

/// Reads the length-prefixed fields of SSH binary formats.
struct SSHReader {
    private var data: Data
    init(_ data: Data) { self.data = Data(data) }

    mutating func readBytes(_ count: Int) -> Data? {
        guard data.count >= count else { return nil }
        let bytes = data.prefix(count)
        data = data.dropFirst(count)
        return Data(bytes)
    }

    mutating func readUInt32() throws -> UInt32 {
        guard let bytes = readBytes(4) else { throw SSHError.invalidKey }
        return bytes.reduce(0) { $0 << 8 | UInt32($1) }
    }

    mutating func readString() throws -> Data {
        let length = Int(try readUInt32())
        guard let bytes = readBytes(length) else { throw SSHError.invalidKey }
        return bytes
    }
}

extension Data {
    init(sshString value: Data) {
        self.init()
        appendUInt32(UInt32(value.count))
        append(value)
    }

    mutating func appendUInt32(_ value: UInt32) {
        append(contentsOf: [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }
}
