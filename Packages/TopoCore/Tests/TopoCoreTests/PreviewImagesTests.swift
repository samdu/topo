import Foundation
import Testing
import TopoCore
import TopoCoreTesting

/// The bounds a phone's save of a preview's picture holds to (`PreviewImages.save`).
struct PreviewImagesTests {
    static let phone = DeviceID("phone-test")
    static let call = "0badf00d-0000-4000-8000-00000000c0de"

    /// Mutant: the count's guard, or the size's, taken out.
    @Test func aPicturePastTheBoundsIsRefused() async throws {
        let database = InMemoryRecordDatabase()
        for n in [0, PreviewImages.most + 1] {
            await #expect(throws: PreviewImages.SaveError.refused) {
                try await PreviewImages.save(call: Self.call, n: n, data: Data([1]), by: Self.phone, to: database)
            }
            #expect(try await database.fetch(PreviewImages.recordID(call: Self.call, n: n)) == nil)
        }
        await #expect(throws: PreviewImages.SaveError.refused) {
            try await PreviewImages.save(call: Self.call, n: 1, data: Data(count: PreviewImages.limit + 1), by: Self.phone, to: database)
        }
        #expect(try await database.fetch(PreviewImages.recordID(call: Self.call, n: 1)) == nil)
        // At the bounds, both are kept.
        try await PreviewImages.save(call: Self.call, n: PreviewImages.most, data: Data(count: PreviewImages.limit), by: Self.phone, to: database)
        #expect(try await PreviewImages.fetch(call: Self.call, n: PreviewImages.most, from: Self.phone, in: database)?.count == PreviewImages.limit)
    }

    /// Mutant: a save that writes over the record there.
    @Test func aSecondPictureUnderOneNameLeavesTheFirst() async throws {
        let database = InMemoryRecordDatabase()
        try await PreviewImages.save(call: Self.call, n: 1, data: Data([1]), by: Self.phone, to: database)
        await #expect(throws: (any Error).self) {
            try await PreviewImages.save(call: Self.call, n: 1, data: Data([2]), by: Self.phone, to: database)
        }
        #expect(try await PreviewImages.fetch(call: Self.call, n: 1, from: Self.phone, in: database) == Data([1]))
    }
}
