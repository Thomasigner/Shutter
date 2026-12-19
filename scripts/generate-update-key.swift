#!/usr/bin/env swift
// Creates the Ed25519 key that signs Shutter.zip for automatic updates and prints its public half,
// which goes into UpdateInstaller.publicKey. Run once; back the private key up somewhere safe.

import CryptoKit
import Foundation

let fm = FileManager.default
let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/shutter", isDirectory: true)
let file = dir.appendingPathComponent("update-signing-key")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

if fm.fileExists(atPath: file.path) {
    fail("A signing key already exists at \(file.path). Not overwriting it.")
}

do {
    try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
} catch {
    fail("Couldn't create \(dir.path): \(error.localizedDescription)")
}

let key = Curve25519.Signing.PrivateKey()

// O_EXCL so a key that appeared in the meantime is never replaced.
let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
guard fd >= 0 else { fail("Couldn't create \(file.path): \(String(cString: strerror(errno)))") }
let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
do {
    try handle.write(contentsOf: Data((key.rawRepresentation.base64EncodedString() + "\n").utf8))
    try handle.close()
} catch {
    fail("Couldn't write \(file.path): \(error.localizedDescription)")
}

FileHandle.standardError.write(Data("Private key saved to \(file.path)\nPublic key:\n".utf8))
print(key.publicKey.rawRepresentation.base64EncodedString())
