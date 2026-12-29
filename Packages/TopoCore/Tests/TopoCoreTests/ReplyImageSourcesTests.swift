import Foundation
import Testing
import TopoCore

@Suite struct ReplyImageSourcesTests {
    private func sources(_ reply: String) -> [String] { ReplyImageSources.find(in: reply).map(\.source) }

    @Test func imagesAreFoundBlockByBlockInTheOrderWritten() {
        let reply = """
        # A chart ![first](a.png)

        Some words, ![second](/home/topo/b.png) and more.

        - item ![third](c.png)

        | x | y |
        |---|---|
        | ![fourth](d.png) | 1 |
        """
        #expect(sources(reply) == ["a.png", "/home/topo/b.png", "c.png", "d.png"])
        #expect(ReplyImageSources.find(in: reply).map(\.alt) == ["first", "second", "third", "fourth"])
    }

    @Test func anImageInCodeIsNone() {
        #expect(sources("`![x](a.png)`\n\n```\n![y](b.png)\n```") == [])
    }

    @Test func anImageWrittenAsALinksWordsIsFound() {
        #expect(sources("[![alt](chart.png)](https://example.com)") == ["chart.png"])
    }

    @Test func aSourceWithASpaceOrAPercentEscapeIsReadAsThePathItNames() {
        let reply = "![a](<my chart.png>) ![b](my%20other.png) ![c](plot(1).png)"
        #expect(ReplyImageSources.files(in: reply) == ["my chart.png", "my other.png", "plot(1).png"])
    }

    @Test func filesAreEachPathOnceAndNeverAWebAddress() {
        let reply = "![a](x.png) ![b](https://example.com/y.png) ![c](x.png) ![d](%2E%2E/z.png)"
        #expect(ReplyImageSources.files(in: reply) == ["x.png", "../z.png"])
    }

    @Test func theRecordNameIsTheNonceAndTheHashOfThePath() {
        let nonce = "answer/" + String(repeating: "a", count: 64)
        let id = ReplyImageSources.recordID(nonce: nonce, path: "chart.png")
        #expect(id.name.hasPrefix("reply-image/" + nonce + "-"))
        let hash = id.name.dropFirst(("reply-image/" + nonce + "-").count)
        #expect(hash.count == 16 && hash.allSatisfy(\.isHexDigit))
        #expect(id == ReplyImageSources.recordID(nonce: nonce, path: "chart.png"))
        #expect(id != ReplyImageSources.recordID(nonce: nonce, path: "chart2.png"))
        #expect(id.name.count <= 255)
    }

    @Test func aPlaceIsAWebAddressAPathOrNeither() {
        #expect(ReplyImageSources.place(ofImage: "https://example.com/i.png") == .web(URL(string: "https://example.com/i.png")!))
        #expect(ReplyImageSources.place(ofImage: "a%20b.png") == .file("a b.png"))
        #expect(ReplyImageSources.place(ofImage: "  ") == .neither)
        #expect(ReplyImageSources.place(ofImage: "a%00.png") == .neither)
    }
}
