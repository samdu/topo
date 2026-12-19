import Foundation
import Testing
@testable import TopoCore
import TopoCoreTesting

@Suite struct NoticeTests {
    let us = "\u{1F}"

    func notice(_ id: String = "hub-1a2b3c4d", detail: String? = "The sprint has seven items.") -> Notice {
        Notice(notice: id, hub: DeviceID("mac-1"), title: "Start the sprint?", body: "Seven items", detail: detail,
               head: "\(id)\(us)\(us)\(us)mac-1\(us)", ids: "ok\(us)later\(us)", titles: "OK\(us)Not now\(us)", flags: "a\(us)a\(us)",
               at: Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// The record carries exactly the fields `docs/cloudkit.md`'s table names, under the id the
    /// notice names, and reads back as it was written, with and without its detail.
    @Test func theRecordReadsBackAsWritten() throws {
        for written in [notice(), notice(detail: nil)] {
            let record = written.record
            #expect(record.type == "Notice")
            #expect(record.id == RecordID("notice/hub-1a2b3c4d"))
            var fields: Set<String> = ["notice", "hub", "title", "body", "head", "ids", "titles", "flags", "at", "sequence"]
            if written.detail != nil { fields.insert("detail") }
            #expect(Set(record.fields.keys) == fields)
            #expect(record.int("sequence") == 1)
            #expect(Notice(record: record) == written)
        }
    }

    /// A notice is created once: a second save under its id is `taken`, and the first stands.
    /// Mutant: a save that writes over what is there.
    @Test(arguments: ContractStore.allCases) func aNoticeIsCreatedOnce(_ kind: ContractStore) async throws {
        let db = try ContractDB(kind)
        try await notice().save(to: db.base)
        var second = notice()
        second.title = "Something else"
        await #expect(throws: Notice.Failure.taken) { try await second.save(to: db.base) }
        let stored = try #require(await db.current(Notice.recordID(notice: "hub-1a2b3c4d")))
        #expect(Notice(record: stored)?.title == "Start the sprint?")
    }

    /// What the push or the record cannot carry is refused at the save, with nothing written,
    /// and a record out of shape does not read as a notice.
    @Test func whatCannotTravelIsRefused() async throws {
        let db = InMemoryRecordDatabase()
        var bad: [Notice] = []
        for id in ["topo-1a2b", "hub-", "hub-ABC", "hub-a.b", "hub-" + String(repeating: "a", count: 33)] { bad.append(notice(id)) }
        var each = notice(); each.title = ""; bad.append(each)
        each = notice(); each.title = String(repeating: "x", count: 101); bad.append(each)
        each = notice(); each.body = String(repeating: "x", count: 101); bad.append(each)
        each = notice(); each.body = ""; bad.append(each)
        each = notice(); each.detail = String(repeating: "x", count: 2_001); bad.append(each)
        each = notice(); each.detail = ""; bad.append(each)
        each = notice(); each.titles = String(repeating: "x", count: 101); bad.append(each)
        each = notice(); each.flags = ""; bad.append(each)
        each = notice(); each.hub = DeviceID(""); bad.append(each)
        each = notice(); each.hub = DeviceID("mac\u{1F}1"); bad.append(each)
        each = notice(); each.hub = DeviceID("mac-" + String(repeating: "a", count: 37)); bad.append(each)
        // Bounded in bytes as well as characters: a wide character costs up to 25.
        each = notice(); each.title = String(repeating: "👨‍👩‍👧‍👦", count: 17); bad.append(each)
        each = notice(); each.titles = String(repeating: "👍", count: 26); bad.append(each)
        each = notice(); each.head = "hub-other\(us)\(us)\(us)mac-1\(us)"; bad.append(each)
        for notice in bad {
            await #expect(throws: (any Error).self) { try await notice.save(to: db) }
            #expect(Notice(record: notice.record) == nil)
        }
        #expect(try await db.fetch(Notice.recordID(notice: "hub-1a2b3c4d")) == nil)
        var wrongID = notice().record
        wrongID = Record(type: wrongID.type, id: RecordID("notice/hub-other"), fields: wrongID.fields)
        #expect(Notice(record: wrongID) == nil)
        var detailNotString = notice().record
        detailNotString.fields["detail"] = .int(1)
        #expect(Notice(record: detailNotString) == nil)
        let most = notice(detail: String(repeating: "x", count: 2_000))
        try await most.save(to: db)
    }
}
