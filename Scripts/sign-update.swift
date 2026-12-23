// Ed25519 signing for update ZIPs. The private key lives only in this Mac's login
// Keychain; installed apps carry the public key (UpdateRelease.signingKey) and
// refuse a download without a valid signature.
//   swift Scripts/sign-update.swift keygen       create the key once, print the public key
//   swift Scripts/sign-update.swift public       print the public key
//   swift Scripts/sign-update.swift sign <file>  print the base64 signature of <file>
import CryptoKit
import Foundation

let service = "com.maccharge.release-signing"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// Runs /usr/bin/security; the key travels through pipes, never through arguments.
func security(_ arguments: [String], input: String? = nil) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = arguments
    let output = Pipe(), stdin = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = stdin
    do { try process.run() } catch { fail("security: \(error.localizedDescription)") }
    if let input { stdin.fileHandleForWriting.write(Data(input.utf8)) }
    try? stdin.fileHandleForWriting.close()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

func storedKey() -> Curve25519.Signing.PrivateKey? {
    let result = security(["find-generic-password", "-s", service, "-w"])
    guard result.status == 0,
          let raw = Data(base64Encoded: result.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
    return try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
}

let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case "keygen":
    if storedKey() != nil { fail("A release key already exists in the Keychain (\(service)).") }
    let key = Curve25519.Signing.PrivateKey()
    let secret = key.rawRepresentation.base64EncodedString()
    // Interactive mode reads the command from stdin, keeping the secret out of ps.
    _ = security(["-i"], input: "add-generic-password -s \(service) -a MacCharge -l \"MacCharge release signing\" -w \(secret)\n")
    guard storedKey()?.rawRepresentation == key.rawRepresentation else { fail("Could not store the key in the Keychain.") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public":
    guard let key = storedKey() else { fail("No release key in the Keychain; run keygen first.") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard arguments.count == 2, let path = arguments.last else { fail("Usage: sign <file>") }
    guard let key = storedKey() else { fail("No release key in the Keychain; run keygen first.") }
    guard let data = FileManager.default.contents(atPath: path) else { fail("Cannot read \(path)") }
    let signature = try key.signature(for: data)
    guard key.publicKey.isValidSignature(signature, for: data) else { fail("Signature self-check failed.") }
    print(signature.base64EncodedString())
default:
    fail("Usage: swift Scripts/sign-update.swift keygen | public | sign <file>")
}
