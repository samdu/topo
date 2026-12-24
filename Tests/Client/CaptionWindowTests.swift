import XCTest
@testable import Topo

/// The caption's window over a long press (#1067): a glance never decodes more than one window
/// of the model's, and the words settled ahead of the window are each drawn once, in order, with
/// none lost or doubled at the seam.
final class CaptionWindowTests: XCTestCase {
    /// Somebody talking: half-second words 40 ms apart, with three quarters of a second's pause
    /// after every fifth, as when each word truly sounds, in seconds from the press. Each word has
    /// a stop inside it, 40 ms of silence a little past its middle, as "purple" does.
    private let said: [HeardWord] = {
        var words: [HeardWord] = []
        var at = 0.43
        for n in 0..<200 {
            words.append(HeardWord(text: "w\(n)", start: at, end: at + 0.5))
            at += n % 5 == 4 ? 1.25 : 0.54
        }
        return words
    }()

    /// The audio of `said`: a tone while a word sounds, a room's hiss between and at its stop.
    private lazy var audio: [Float] = Self.sound(said, seconds: 100)

    private static func sound(_ words: [HeardWord], seconds: Int) -> [Float] {
        var seed: UInt32 = 1067
        var samples = (0..<(seconds * Ear.rate)).map { _ -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.001
        }
        for word in words where Int(word.end * Double(Ear.rate)) < samples.count {
            let stop = word.start + (word.end - word.start) * 0.55
            for at in Int(word.start * Double(Ear.rate))..<Int(word.end * Double(Ear.rate)) {
                let time = Double(at) / Double(Ear.rate)
                if time < stop || time >= stop + 0.04 { samples[at] = 0.3 * Float(sin(Double(at) * 0.07)) }
            }
        }
        return samples
    }

    /// A decode that heard `words` and said them.
    private static func glimpse(_ words: [HeardWord]) -> Glimpse {
        Glimpse(text: words.map(\.text).joined(separator: " "), words: words)
    }

    /// What a decode of `window` hears, the way Parakeet does: any word with a tenth of a second
    /// of its sound inside the window, the tail of one included, is heard whole; and its times
    /// abut, as a word's tokens do, sharing each gap between two words out at a place anywhere
    /// from 0.4 s before the gap's middle to 0.1 s after it, so that a word's start runs into the
    /// pause before it or its sound runs past its end.
    private func decode(_ window: Range<Int>) -> Glimpse {
        let from = Double(window.lowerBound) / Double(Ear.rate)
        let to = Double(window.upperBound) / Double(Ear.rate)
        let heard = said.indices.filter {
            min(said[$0].end, to) - max(said[$0].start, from) >= 0.1 && said[$0].end <= to
        }
        func boundary(_ n: Int) -> Double {
            guard n > 0 else { return said[0].start - 0.3 }
            let middle = (said[n - 1].end + said[n].start) / 2
            return middle - 0.4 + 0.5 * Double(n * 7 % 10) / 10
        }
        let words = heard.map { n in
            HeardWord(text: said[n].text, start: max(0, boundary(n) - from),
                      end: (n + 1 < said.count ? boundary(n + 1) : said[n].end) - from)
        }
        return Glimpse(text: words.map(\.text).joined(separator: " "), words: words)
    }

    func testAGlanceDecodesOneWindowAtMostAndTheCaptionHasEveryWordOnce() {
        var caption = CaptionWindow()
        var drawn = ""
        for second in 2...90 {
            let window = caption.window(of: second * Ear.rate)
            XCTAssertLessThanOrEqual(window.count, CaptionWindow.longest, "the glance at \(second) s decoded more than one window")
            drawn = caption.heard(decode(window), over: window, audio: Array(audio[window]))
        }
        XCTAssertGreaterThan(caption.from, 60 * Ear.rate, "the window never moved on")
        let heard = said.filter { $0.end <= 90 }.map(\.text)
        XCTAssertEqual(drawn.split(separator: " ").map(String.init), heard,
                       "a word was lost, doubled or moved at a seam")
    }

    /// A decode's boundary can lie anywhere in a pause, and a word's start can run back into the
    /// pause before it: the seam is the pause's middle, and the words settled are those before the
    /// boundary inside it, not those before whichever boundary has silence near it. The times and
    /// sounds are those of a real decode of "lanterns. Purple elephants".
    func testTheSeamCountsTheWordsByTheBoundaryInsideThePause() {
        let heard = [HeardWord(text: "lanterns.", start: 1.92, end: 2.96),
                     HeardWord(text: "Purple", start: 2.96, end: 3.36),
                     HeardWord(text: "elephants", start: 3.44, end: 4.00)]
        let sounds = [HeardWord(text: "lanterns.", start: 2.14, end: 2.55),
                      HeardWord(text: "Purple", start: 3.29, end: 3.83),
                      HeardWord(text: "elephants", start: 3.90, end: 4.55)]
        let seam = CaptionWindow.seam(heard, ready: 2, heardFor: 12, audio: Self.sound(sounds, seconds: 12))
        XCTAssertEqual(seam?.words, 1, "the seam settled \(seam?.words ?? 0) words, not those before the pause")
        let at = Double(seam?.at ?? 0) / Double(Ear.rate)
        XCTAssertTrue(at > 2.55 && at < 3.29, "the seam is at \(at) s, not in the pause between 2.55 s and 3.29 s")
    }

    /// The gap between two words said together is as quiet as a pause but shorter, and is no
    /// seam even with the decode's boundary in it.
    func testAGapBetweenWordsSaidTogetherIsNoSeam() {
        let words = (0..<24).map { HeardWord(text: "w\($0)", start: 0.54 * Double($0), end: 0.54 * Double($0) + 0.5) }
        let heard = words.map { HeardWord(text: $0.text, start: $0.start - 0.02, end: $0.end + 0.02) }
        XCTAssertNil(CaptionWindow.seam(heard, ready: 12, heardFor: 12, audio: Self.sound(words, seconds: 12)),
                     "a 40 ms gap between words was taken for a pause")
    }

    /// The cut is the pause's middle, wherever in it the decode put its boundary, so that the
    /// window starts as far from either word's sound as the pause allows.
    func testTheCutIsThePausesMiddle() {
        let sounds = [HeardWord(text: "a", start: 1.0, end: 2.0), HeardWord(text: "b", start: 3.0, end: 4.0),
                      HeardWord(text: "c", start: 4.04, end: 5.0)]
        let heard = [HeardWord(text: "a", start: 0.8, end: 2.1), HeardWord(text: "b", start: 2.1, end: 4.02),
                     HeardWord(text: "c", start: 4.02, end: 5.0)]
        let seam = CaptionWindow.seam(heard, ready: 2, heardFor: 12, audio: Self.sound(sounds, seconds: 12))
        XCTAssertEqual(seam?.words, 1)
        XCTAssertEqual(Double(seam?.at ?? 0) / Double(Ear.rate), 2.5, accuracy: 0.02,
                       "the cut is not the middle of the pause between 2 s and 3 s")
    }

    /// Speech with no pause in it settles nothing: a seam anywhere in it would split a word.
    func testSpeechWithNoPauseSettlesNothing() {
        let words = (0..<24).map { HeardWord(text: "w\($0)", start: 0.5 * Double($0), end: 0.5 * Double($0) + 0.5) }
        var caption = CaptionWindow()
        let window = caption.window(of: 12 * Ear.rate)
        _ = caption.heard(Self.glimpse(words), over: window, audio: Self.sound(words, seconds: 12))
        XCTAssertEqual(caption.from, 0, "a seam was cut in speech with no pause")
    }

    /// Speech with no pause for 13 s is cut at its quietest place anyway, rather than let the
    /// window reach 15 s and drop all of it from the caption.
    func testAWindowOutOfTimeIsCutWithNoPause() {
        let words = (0..<26).map { HeardWord(text: "w\($0)", start: 0.5 * Double($0), end: 0.5 * Double($0) + 0.5) }
        var caption = CaptionWindow()
        let window = caption.window(of: 13 * Ear.rate)
        let drawn = caption.heard(Self.glimpse(words), over: window, audio: Self.sound(words, seconds: 13))
        XCTAssertGreaterThan(caption.from, 0, "a window out of time settled nothing")
        XCTAssertEqual(drawn.split(separator: " ").count, words.count, "settling dropped or doubled a word")
    }

    /// The quiet a window opens on is no seam, even when the decode has run its first word back
    /// into it far enough to put a boundary there: the word's sound is after it.
    func testTheQuietAWindowOpensOnIsNoSeam() {
        let sounds = (0..<24).map { HeardWord(text: "w\($0)", start: 0.6 + 0.5 * Double($0), end: 1.1 + 0.5 * Double($0)) }
        var heard = sounds
        heard[0] = HeardWord(text: "w0", start: 0, end: 0.3)
        heard[1] = HeardWord(text: "w1", start: 0.3, end: 1.6)
        XCTAssertNil(CaptionWindow.seam(heard, ready: 12, heardFor: 12, audio: Self.sound(sounds, seconds: 12)),
                     "the quiet before the first word was taken for a pause")
    }

    /// A window out of time that opens on quiet, as a press does and as every window after a
    /// seam does, is cut after its first word, not in the quiet before it, which would settle that
    /// word ahead of its sound for the next glance to hear again; and the next glance is cut on.
    func testAWindowOutOfTimeOpeningOnQuietIsCutAfterItsFirstWord() {
        let words = (0..<26).map { HeardWord(text: "w\($0)", start: 0.4 + 0.5 * Double($0), end: 0.4 + 0.5 * Double($0) + 0.5) }
        let audio = Self.sound(words, seconds: 15)
        var caption = CaptionWindow()
        var drawn = ""
        for count in [13 * Ear.rate, 14 * Ear.rate] {
            let window = caption.window(of: count)
            let from = Double(window.lowerBound) / Double(Ear.rate)
            let to = Double(window.upperBound) / Double(Ear.rate)
            let heard = words.filter { min($0.end, to) - max($0.start, from) >= 0.1 && $0.end <= to }
                .map { HeardWord(text: $0.text, start: max(0, $0.start - from), end: $0.end - from) }
            drawn = caption.heard(Self.glimpse(heard), over: window, audio: Array(audio[window]))
            XCTAssertGreaterThan(Double(caption.from) / Double(Ear.rate), 0.9,
                                 "the window was cut at \(Double(caption.from) / Double(Ear.rate)) s, before its first word ended")
        }
        XCTAssertEqual(Array(drawn.split(separator: " ").prefix(3)), ["w0", "w1", "w2"],
                       "the first words were doubled or lost: \(drawn.prefix(40))")
    }

    /// A glance held up past the margin decodes the last window, never the whole of what waited.
    func testALateGlanceDecodesTheLastWindowAlone() {
        var caption = CaptionWindow()
        let window = caption.window(of: 40 * Ear.rate)
        XCTAssertEqual(window, (25 * Ear.rate)..<(40 * Ear.rate))
    }

    /// An engine that gives no word's times settles nothing and still decodes one window at most.
    func testAGlimpseWithNoTimesIsStillOneWindow() {
        var caption = CaptionWindow()
        var drawn = ""
        for second in 2...60 {
            let window = caption.window(of: second * Ear.rate)
            XCTAssertLessThanOrEqual(window.count, CaptionWindow.longest)
            drawn = caption.heard(Glimpse(text: "heard \(second)", words: []), over: window, audio: [])
        }
        XCTAssertEqual(drawn, "heard 60")
    }

    /// The caption is the decode's text, not its words' times joined: under 10 s it is what the
    /// decode said, as it always was, and a decode whose times leave part of its text out is drawn
    /// whole and settles nothing.
    func testTheCaptionIsTheDecodesTextWhereItsTimesLeaveSomeOut() {
        var caption = CaptionWindow()
        let short = caption.window(of: 3 * Ear.rate)
        XCTAssertEqual(caption.heard(Glimpse(text: "hello world", words: [HeardWord(text: "world", start: 1, end: 1.5)]),
                                     over: short, audio: Array(audio[short])), "hello world")
        let long = caption.window(of: 12 * Ear.rate)
        let glimpse = decode(long)
        let partial = Glimpse(text: "said first " + glimpse.text, words: glimpse.words)
        XCTAssertEqual(caption.heard(partial, over: long, audio: Array(audio[long])), partial.text)
        XCTAssertEqual(caption.from, 0, "a decode whose times leave words out settled some")
    }

    /// FluidAudio's pieces into words: a piece that begins a word starts one, the rest join it.
    func testPiecesSpellWordsWithTheirTimes() {
        let pieces = [
            HeardWord.Piece(text: "pur", beginsWord: true, start: 0.1, end: 0.2),
            HeardWord.Piece(text: "ple", beginsWord: false, start: 0.2, end: 0.35),
            HeardWord.Piece(text: "", beginsWord: true, start: 0.5, end: 0.5),
            HeardWord.Piece(text: "ele", beginsWord: false, start: 0.5, end: 0.6),
            HeardWord.Piece(text: "phants", beginsWord: false, start: 0.6, end: 0.9),
        ]
        XCTAssertEqual(HeardWord.words(pieces), [
            HeardWord(text: "purple", start: 0.1, end: 0.35),
            HeardWord(text: "elephants", start: 0.5, end: 0.9),
        ])
    }
}
