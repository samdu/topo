import Testing
@testable import TopoCore

@Suite struct ThingVersionTests {
    private func version(_ files: [String: String], others: [String: String] = [:]) -> Thing.Version {
        var thing = Thing(slug: "a", title: "A", symbol: "star", files: files)
        thing.others = others
        return thing.version
    }

    /// Two devices with the same page have the same version, whatever each keeps beside it.
    @Test func itIsThePagesTextAndWhatItKeepsApart() {
        let page = ["index.html": "x", "thing.json": "{}"], one = version(page)
        #expect(one == version(page.merging(["AGENTS.md": "b", "shelf.json": Thing.placed(pinned: true, archived: false)]) { $1 }, others: ["a.png": "stamp"]))
        #expect(one.page != version(["index.html": "y", "thing.json": "{}"]).page)
        #expect(one.page != version(["index.html": "x"]).page)
        // A name's end is not taken for its text's start.
        #expect(version(["ab": "c"]).page != version(["a": "bc"]).page)
        let kept = version(page.merging(["data.json": "1"]) { $1 })
        #expect(kept.page == one.page && kept.data != one.data)
    }

    @Test func itIsReadBackFromACall() {
        let one = version(["index.html": "x"])
        #expect(Thing.Version(one.description) == one)
        for wrong in ["", ".", one.page, one.description + "0", "--appearance.dark", one.page + "." + one.page + "." + one.page] { #expect(Thing.Version(wrong) == nil) }
    }
}
