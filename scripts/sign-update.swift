#!/usr/bin/env swift
// Prints the base64 Ed25519 signature of a file, e.g. Shutter.zip > Shutter.zip.sig.
// Uses ~/.config/shutter/update-signing-key unless SHUTTER_SIGNING_KEY points elsewhere.

import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let args = CommandLine.arguments.dropFirst()
guard args.count == 1, let path = args.first else { fail("usage: sign-update.swift <file>") }

let keyPath = ProcessInfo.processInfo.environment["SHUTTER_SIGNING_KEY"]
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/shutter/update-signing-key").path

let key: Curve25519.Signing.PrivateKey
do {
    let text = try String(contentsOfFile: keyPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw = Data(base64Encoded: text) else { fail("\(keyPath) isn't a signing key") }
    key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
} catch {
    fail("Couldn't read the signing key at \(keyPath): \(error.localizedDescription)")
}

do {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let signature = try key.signature(for: data)
    guard key.publicKey.isValidSignature(signature, for: data) else { fail("Signature didn't verify") }
    print(signature.base64EncodedString())
} catch {
    fail("Couldn't sign \(path): \(error.localizedDescription)")
}
