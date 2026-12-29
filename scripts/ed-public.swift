#!/usr/bin/env swift
// Prints the public half, in base64, of the ed25519 seed read in base64 from standard input: what
// a hub's SUPublicEDKey must be for it to take updates that seed signs (scripts/hub-release.sh).
import CryptoKit
import Foundation

let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
guard let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
    FileHandle.standardError.write(Data("not an ed25519 seed in base64\n".utf8))
    exit(1)
}
print(key.publicKey.rawRepresentation.base64EncodedString())
