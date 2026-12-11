import Foundation
import Testing
import TopoCore
import TopoCoreTesting

struct TurnAttachmentTests {
    static let nonce = "0a1b2c3d-0000-4000-8000-00000000abcd"

    @Test func bothKindsAndBothHowsAreRead() throws {
        let image = try #require(AttachmentLine.find(in: "note\n\n[Attached in Topo from this phone: an image, kept at /home/topo/shared/\(Self.nonce)/IMG 1 (2).jpeg (80168 bytes)]"))
        #expect(image.kind == .image && image.nonce == Self.nonce && image.name == "IMG 1 (2).jpeg")
        #expect(image.path == "/home/topo/shared/\(Self.nonce)/IMG 1 (2).jpeg")
        let file = try #require(AttachmentLine.find(in: "[Shared with Topo from another app: a file, kept at /home/topo/shared/\(Self.nonce)/a.pdf (3 bytes)]"))
        #expect(file.kind == .file && file.how == "Shared with Topo from another app")
        #expect(AttachmentLine.find(in: file.path, kind: .image) == nil)
        // A file's name may carry the other marker's words: the first marker in the line is the one.
        let odd = try #require(AttachmentLine.find(in: "[Attached in Topo from this phone: a file, kept at /home/topo/shared/\(Self.nonce)/x: an image, kept at y (1 bytes)]"))
        #expect(odd.kind == .file && odd.name == "x: an image, kept at y")
    }

    @Test func onlyThePhonesOwnLineIsTaken() {
        for text in [
            "[Sent by me: an image, kept at /home/topo/shared/\(Self.nonce)/a.jpeg (1 bytes)]",
            "[Attached in Topo from this phone: an image, kept at /etc/passwd (1 bytes)]",
            "[Attached in Topo from this phone: an image, kept at /home/topo/shared/\(Self.nonce)/../../x (1 bytes)]",
            "[Attached in Topo from this phone: an image, kept at /home/topo/shared/\(Self.nonce)/.hidden (1 bytes)]",
            "[Attached in Topo from this phone: an image, kept at /home/topo/shared/UPPER/a.jpeg (1 bytes)]",
            "x [Attached in Topo from this phone: an image, kept at /home/topo/shared/\(Self.nonce)/a.jpeg (1 bytes)]",
            "[Attached in Topo from this phone: an image, kept at /home/topo/shared/\(Self.nonce)/a.jpeg (one bytes)]",
        ] {
            #expect(AttachmentLine.find(in: text) == nil, "\(text)")
        }
    }

    @Test func theFileIsSavedOnceAndFetchedByTheTurnsNonce() async throws {
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: "[Attached in Topo from this phone: a file, kept at /home/topo/shared/\(Self.nonce)/a.pdf (3 bytes)]"))
        #expect(try await TurnAttachment.fetch(line, from: database) == .none)
        try await TurnAttachment.save(line, data: Data("pdf".utf8), by: DeviceID("phone"), to: database)
        let first = try #require(try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)))
        // A turn sent again saves again under the same nonce: the record there is taken as done,
        // and nothing is written over it, whatever the second save carries.
        try await TurnAttachment.save(line, data: Data("PDF".utf8), by: DeviceID("pad"), to: database)
        #expect(try await TurnAttachment.fetch(line, from: database) == .file(Data("pdf".utf8)))
        let after = try #require(try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)))
        #expect(after.changeTag == first.changeTag)
        #expect(after.fields["device"] == first.fields["device"])
        #expect(try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce))?.type == TurnAttachment.recordType)
        // A line naming another file under the same nonce is not given this one.
        let other = try #require(AttachmentLine.find(in: "[Attached in Topo from this phone: a file, kept at /home/topo/shared/\(Self.nonce)/b.pdf (3 bytes)]"))
        #expect(try await TurnAttachment.fetch(other, from: database) == .none)
    }

    @Test func aFileOverTheLimitIsRefusedNotCut() async throws {
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: "[Attached in Topo from this phone: a file, kept at /home/topo/shared/\(Self.nonce)/a.bin (1 bytes)]"))
        await #expect(throws: TurnAttachment.SaveError.tooLarge) {
            try await TurnAttachment.save(line, data: Data(count: TurnAttachment.limit + 1), by: DeviceID("phone"), to: database)
        }
        #expect(try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) == nil)
    }
}
