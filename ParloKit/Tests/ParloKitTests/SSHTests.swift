import Foundation
import Testing
@testable import ParloKit

/// Throwaway keys made with ssh-keygen for these tests only.
/// They are parser fixtures, not credentials for a real host.
/// `.gitleaks.toml` allowlists this file; do not put a real key here.
private enum TestKeys {
    static let ed25519 = """
-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACBPNLVImw53XFI+YAKkzj6qhqBn75mk4zViTbPo4AUwbgAAAIhAzPkeQMz5
HgAAAAtzc2gtZWQyNTUxOQAAACBPNLVImw53XFI+YAKkzj6qhqBn75mk4zViTbPo4AUwbg
AAAEDKn2Qr/O2W3i2LzslUzRxK7SSad1LMm3lesW0CROiCxE80tUibDndcUj5gAqTOPqqG
oGfvmaTjNWJNs+jgBTBuAAAABHRlc3QB
-----END OPENSSH PRIVATE KEY-----
"""
    static let ed25519Public = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE80tUibDndcUj5gAqTOPqqGoGfvmaTjNWJNs+jgBTBu test"
    static let ecdsa = """
-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAaAAAABNlY2RzYS
1zaGEyLW5pc3RwMjU2AAAACG5pc3RwMjU2AAAAQQRVsXQGnu8ezz8sFqaKq2jpm3DLU92B
/vVpMtcKVhYoHJG9fJZPP0uzq7O1z4rm7xMsuitlH2dCkeqOpJzzicrLAAAAoPnm4TX55u
E1AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBFWxdAae7x7PPywW
poqraOmbcMtT3YH+9Wky1wpWFigckb18lk8/S7Ors7XPiubvEyy6K2UfZ0KR6o6knPOJys
sAAAAgbnWQ/sxXR8JsvunB6pR3BYFGU7SdcpGtRDzYycF6oS8AAAAEdGVzdAECAwQ=
-----END OPENSSH PRIVATE KEY-----
"""
    static let ecdsaPublic = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBFWxdAae7x7PPywWpoqraOmbcMtT3YH+9Wky1wpWFigckb18lk8/S7Ors7XPiubvEyy6K2UfZ0KR6o6knPOJyss= test"
    static let encrypted = """
-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABBx4k/p9M
OIruEQeDNYjwUnAAAAGAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAINFCPC16tVklnkNv
a70TwPs7MCLW3jzTWienDOXP0BoGAAAAkCajH0UstXrE+1GOFU9KPTeMZOoJ47YEdtAKpi
Ft/CExv81Orwp6vkJTBAjw/KxbQNMQcPG8Iy7AT4V4rioTfoRsptf4sWaIoytXaOoNUnSu
lfOu0lE/eSoeT27Aq0BlQkQBbQXTWXWP0XHA2UsnB1sqiGeV1NT03vEgcYHdAM23FFwafK
lUJVgqNNKC+chewQ==
-----END OPENSSH PRIVATE KEY-----
"""
    static let rsa = """
-----BEGIN RSA PRIVATE KEY-----
MIICXAIBAAKBgQC1CCStwlrbxlWNswejwD3lldcdHJ9jkjSYyZJn2aPdCzAXWAN9
APxdVhgWHo9lvMOqD/6X/ZKcXNUasEDTIXEAk7nwPIv12lz2W2suTR9k3lVidW8X
ZV4HCPB8P5Cnd5tnAJeMMV4sclLm7WY2/a2U4LqcDtHpa9P1vEVvaW2XRwIDAQAB
AoGBALH7dJxFFjE3OMvctWkgS3qaK+kaR/aMOxvwKfniN0HOixSYWq2et39Ictvk
ZdV/ldtwaD2kd201s+rOWJ17Jm3j6eQGicdfMOcw4TwSJhEtKA8Rf5I95R7Qn2Ax
03dKMK0vQrJDSHMaAXgBOmNqFNGoGK8XFO7OedV/tVkbdOWJAkEA4vHBa3Sd4f8e
pHyXT+6UdFVXnwPCLiTBZf6PYSkp/o0sTjncDiX+z0RZPzkXqGH5lWfCorDB/olA
MvHPg+f3NQJBAMw1kzQwg4H7f5uIG3uroDwxcXYGXnaZ+pjjZ3yDDRtCIO9u692V
bw1zZCN+MwSj3NC2OWbmmkOrvaGpoaZFGAsCQGOL3ebPmW2HZZ6LFCg4o5+/y5Zx
pJxu/PJLTgM1djk1HYkWsiL2oaWy+l7UIT938m2JvQN1+zI2bBWsofTfLD0CQEY6
HneSP4eSAB5yvlDXgvFwZ36ZTh8ncQDnI420W+uF4GG3GbJIU7qidkumeNEdsTCt
miwDHgYrp7lS5t6RYGUCQBmRB9qRwVwoqw6ineQxeI5NlUjjXTETmBV0vZ6GGhSl
r2hfsiSJVB0vVZphd7ucm1h0I3pkNVA6u+SUhZZRyy0=
-----END RSA PRIVATE KEY-----
"""
}

struct SSHKeyTests {
    @Test func readsEd25519Keys() throws {
        #expect(try SSHKeys.publicKeyLine(fromOpenSSH: TestKeys.ed25519, comment: "test") == TestKeys.ed25519Public)
    }

    @Test func readsECDSAKeys() throws {
        #expect(try SSHKeys.publicKeyLine(fromOpenSSH: TestKeys.ecdsa, comment: "test") == TestKeys.ecdsaPublic)
    }

    @Test func refusesEncryptedAndRSAKeys() {
        #expect(throws: SSHError.encryptedKey) { try SSHKeys.privateKey(fromOpenSSH: TestKeys.encrypted) }
        #expect(throws: SSHError.unsupportedKey("RSA")) { try SSHKeys.privateKey(fromOpenSSH: TestKeys.rsa) }
        #expect(throws: SSHError.invalidKey) { try SSHKeys.privateKey(fromOpenSSH: "hello") }
    }

    @Test func generatedKeysReadBack() throws {
        let pair = SSHKeys.generateEd25519(comment: "phone")
        #expect(pair.privateKey.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----"))
        #expect(try SSHKeys.publicKeyLine(fromOpenSSH: pair.privateKey, comment: "phone") == pair.publicKey)
    }

    @Test func comparesAndFingerprintsKeys() {
        #expect(SSHKeys.sameKey(TestKeys.ed25519Public, TestKeys.ed25519Public.replacingOccurrences(of: " test", with: "")))
        #expect(!SSHKeys.sameKey(TestKeys.ed25519Public, TestKeys.ecdsaPublic))
        #expect(SSHKeys.fingerprint(of: TestKeys.ed25519Public) == "SHA256:xXZQIfY8RnA77JdsteuKF8yeIVJcAj6qOxXId2WVY0U")
    }

    @Test func summarizesResults() {
        let result = SSHCommandResult(stdout: "hi", stderr: "warn", exitStatus: 1, hostKey: "")
        #expect(result.summary == "hi\n[stderr]\nwarn\n[exit status 1]")
    }
}

/// Runs against a real server when PARLO_SSH_TEST_HOST is set, for example
/// a throwaway sshd on 127.0.0.1. Skipped otherwise.
struct SSHIntegrationTests {
    static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: environment["PARLO_SSH_TEST_HOST"] != nil))
    func runsACommand() async throws {
        let env = Self.environment
        let keyPath = try #require(env["PARLO_SSH_TEST_KEY"])
        var configuration = SSHConfiguration(
            host: env["PARLO_SSH_TEST_HOST"]!,
            port: Int(env["PARLO_SSH_TEST_PORT"] ?? "22") ?? 22,
            username: env["PARLO_SSH_TEST_USER"] ?? NSUserName(),
            privateKey: try String(contentsOfFile: keyPath, encoding: .utf8)
        )
        let result = try await SSHCommandRunner.run("echo hello; echo oops >&2; exit 3", configuration: configuration)
        #expect(result.stdout == "hello\n")
        #expect(result.stderr == "oops\n")
        #expect(result.exitStatus == 3)
        #expect(!result.hostKey.isEmpty)

        configuration.knownHostKey = result.hostKey
        #expect(try await SSHCommandRunner.run("true", configuration: configuration).exitStatus == 0)

        configuration.knownHostKey = TestKeys.ed25519Public
        await #expect(throws: SSHError.hostKeyChanged) { try await SSHCommandRunner.run("true", configuration: configuration) }

        configuration.knownHostKey = result.hostKey
        configuration.privateKey = SSHKeys.generateEd25519().privateKey
        await #expect(throws: SSHError.authenticationFailed) { try await SSHCommandRunner.run("true", configuration: configuration) }
    }
}
