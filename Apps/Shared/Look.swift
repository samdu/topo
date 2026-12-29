import SwiftUI

/// Every value the interface draws with, in one place: colours, surfaces, radii, paddings, sizes
/// and type. A view reads it from the environment (`@Environment(\.look)`) and carries no literal
/// of its own — a number written inline is a number nothing outside the source can reach, and the
/// point of this type is that the interface is adjustable from outside the views. A view that
/// needs a value the look does not have adds a field here.
///
/// `Theme` is the palette these defaults are drawn from, so the colour rule is the same one: the
/// colour says who is on the other end and never says state.
///
/// The values differ by screen, because a watch, a phone and a television are different distances
/// from the eye; the fields do not, so one transcript view draws on all three. `Look()` is the
/// look of the screen it is compiled for, and `Look(.watch)`, `Look(.tv)` and `Look(.phone)` are
/// reachable from any of them — which is how one screen's transcript is drawn under another's
/// look, in a preview or in a render.
///
/// The values are held behind one pointer, copied when a copy is changed. A view that reads the
/// look keeps it in itself, every modifier around that view keeps the view, and SwiftUI builds
/// them all on the main thread's stack, which an iPhone gives 1008 KB: held inline, the look's
/// kilobytes are there once for each of them, and the chat alone runs the stack out.
@dynamicMemberLookup
struct Look: Equatable, Sendable, CustomReflectable {
    private var held: Held

    init(_ screen: Screen = .current) { held = Held(Values(screen)) }

    subscript<Value>(dynamicMember value: WritableKeyPath<Values, Value>) -> Value {
        get { held.values[keyPath: value] }
        set {
            if !isKnownUniquelyReferenced(&held) { held = Held(held.values) }
            held.values[keyPath: value] = newValue
        }
    }

    /// The values and not the pointer: what a look is walked by, field by field.
    var customMirror: Mirror { Mirror(reflecting: held.values) }

    static func == (a: Look, b: Look) -> Bool { a.held === b.held || a.held.values == b.held.values }

    /// Changed only by the one look that holds it, so no two threads ever change one.
    private final class Held: @unchecked Sendable {
        var values: Values
        init(_ values: Values) { self.values = values }
    }

    /// What a look holds: `look.composer` is this one's.
    struct Values: Equatable, Sendable {
        var transcript: Transcript
        /// What Topo's words are drawn as when they are more than a paragraph: headings, lists,
        /// quotes, rules and code.
        var markdown: Markdown
        /// The person's own turn, which is enclosed.
        var bubble: Enclosure
        /// Topo's turn, which is not: the same fields set to nothing, so the words sit in the column
        /// as plain text. It is a field rather than a branch in the view, so a look that wants Topo's
        /// side drawn differently says so here and no view changes.
        var plain: Enclosure
        /// The glass a cabochon is cut from. One value, so the mark in the navigation bar and the
        /// microphone are poured from the same slab.
        var jewel: Jewel
        /// How a mark is pressed into a cabochon. One value, so the octopus in the bar and the
        /// microphone in the well are cut to the same depth.
        var press: Press
        /// The mark at the trailing edge of the navigation bar.
        var badge: Badge
        /// The sheet the badge opens.
        var settings: Settings
        /// The lozenge under the transcript, and the microphone set into it.
        var composer: Composer
        /// The person's next turn: the field it is written in, in the glass, and the row it is drawn
        /// in at the end of the transcript.
        var draft: Draft
        /// The controls at the leading edge of the navigation bar.
        var bar = Bar()
        /// Topo himself, over the chat.
        var mascot: Mascot
        /// What the models the chat offers are called.
        var mind = Mind()
        /// What stands in the transcript's place until the log has been read.
        var reading = Reading()
        /// The bars that show what a new install is still fetching and preparing.
        var setup = Setup()
        /// The row under a person's turn saying what the guest did before it answered.
        var work = Work()
        /// The Things beside the chat.
        var things = Things()

        init(_ screen: Screen = .current) {
            transcript = Transcript(screen)
            markdown = Markdown(screen)
            bubble = .bubble(screen)
            plain = .plain
            jewel = Jewel()
            press = Press()
            badge = Badge()
            settings = Settings()
            composer = Composer()
            draft = Draft(screen)
            mascot = Mascot()
        }
    }

    /// The three screens the client is drawn on.
    enum Screen: String, Equatable, Sendable, CaseIterable {
        case phone, watch, tv

        /// The screen this build draws on. The iPad and the hub take the phone's.
        static var current: Screen {
            #if os(watchOS)
            .watch
            #elseif os(tvOS)
            .tv
            #else
            .phone
            #endif
        }
    }

    /// The column the turns are set in, and the type they are set in.
    struct Transcript: Equatable, Sendable {
        /// Between one turn and the next.
        var spacing: CGFloat
        /// Between a turn's words and its time.
        var captionSpacing: CGFloat
        /// From the column to the edge of the screen.
        var horizontalPadding: CGFloat
        /// How wide the column is allowed to become on a screen wider than it.
        var maximumLineWidth: CGFloat
        /// Room kept clear after Topo's own turns, in points, on their trailing side: the margin
        /// he stands in beside his replies. On the phone it is 70, tuned on a device rather than
        /// derived from his box: narrower than his picture at a scale of 1 with its clearance, so
        /// he can be trapped beside the column; the ends of lines that stop short of the column's
        /// edge add to it; none on the watch and the television, where he is not drawn.
        var replyTrailingInset: CGFloat
        /// Room kept clear before the person's own turns, in points, on their leading side, so both
        /// sides of the conversation are indented alike: the same as `replyTrailingInset` on every
        /// screen by default, and read in the same range. A bubble wraps within what is left.
        var personLeadingInset: CGFloat
        /// A turn's words.
        var bodyFont: Font
        /// A time.
        var labelFont: Font
        /// The line at the head of the transcript saying this screen is only watching, and the
        /// chat's notices in the navigation bar (`ChatNotices`). `look.json` sets it no larger
        /// than `largestNotice`.
        var noticeFont: Font
        /// The largest `noticeFont` a document sets, in points: two lines of it fit the navigation
        /// bar beside the badge, so a notice there never reaches down over the transcript.
        static let largestNotice: Double = 15
        /// The least a notice in the bar is drawn at, as a share of `noticeFont`: one whose words
        /// do not fit its two lines between the bar's controls and the badge is drawn smaller,
        /// down to this, before any of it is cut.
        var noticeLeastScale: CGFloat = 0.65
        /// A turn's words.
        var text: Color = Theme.text
        /// A time, and the notice.
        var caption: Color = Theme.textMuted
        /// A failure the chat reports in the navigation bar: the one line of the chat whose
        /// colour says state, since it is the one that must not read as a caption.
        var trouble: Color = .red

        init(_ screen: Screen = .current) {
            switch screen {
            case .watch:
                spacing = 8
                captionSpacing = 2
                horizontalPadding = 2
                maximumLineWidth = .infinity
                replyTrailingInset = 0
                personLeadingInset = 0
                bodyFont = .system(.footnote)
                labelFont = .system(.caption2).weight(.semibold)
                noticeFont = .system(.caption2)
            case .tv:
                spacing = 24
                captionSpacing = 4
                horizontalPadding = 48
                maximumLineWidth = 1100
                replyTrailingInset = 0
                personLeadingInset = 0
                bodyFont = .system(.title3)
                labelFont = .system(.caption).weight(.semibold)
                noticeFont = .system(.caption)
            case .phone:
                spacing = 14
                captionSpacing = 2
                horizontalPadding = 16
                maximumLineWidth = 672
                replyTrailingInset = 70
                personLeadingInset = 70
                bodyFont = .system(.body)
                labelFont = .system(.caption).weight(.semibold)
                noticeFont = .system(.caption)
            }
        }
    }

    /// Topo's words as blocks (`MarkdownText`): the room between them, how a list is indented,
    /// the type of a heading and of code, what a code block is drawn on, and a table's grid. A paragraph is
    /// drawn in the transcript's own `bodyFont` and `text`, as the transcript draws words.
    struct Markdown: Equatable, Sendable {
        /// Between one block of a reply and the next: two paragraphs, a list and a fence.
        var blockSpacing: CGFloat
        /// How far each list a block sits inside leads it in.
        var listIndent: CGFloat
        /// Between a list item's marker and its words.
        var markerSpacing: CGFloat
        /// A heading of level 1, 2, and 3 or deeper.
        var heading1Font: Font
        var heading2Font: Font
        var heading3Font: Font
        /// Code, inline and fenced. Drawn monospaced whatever this names, since code is
        /// monospaced by definition and a document's font names no design.
        var codeFont: Font
        /// Code's ink, inline and fenced.
        var codeInk: Color = Theme.text
        /// A link's words, which are underlined: the one part of a reply that is a tap target.
        var linkInk: Color = Theme.primary
        /// What a fenced block is drawn on: an enclosure of its own inside the reply.
        var codeBlock: Enclosure
        /// A code line longer than the column: scrolled sideways inside its enclosure, or
        /// wrapped. A watch's crown and a television's remote move the transcript and nothing
        /// inside it, so there it wraps.
        var codeOverflow: CodeOverflow
        /// The bar down the leading side of a quote, and its width. A quote inside a quote draws
        /// one for each level it is inside.
        var quoteBar: Color = Theme.textMuted
        var quoteBarWidth: CGFloat
        /// Between a bar and what comes after it: the next level's bar, or the words.
        var quoteIndent: CGFloat
        /// A quote's words.
        var quoteText: Color = Theme.textMuted
        /// A list item's marker, and a rule.
        var marker: Color = Theme.textMuted
        /// A rule's thickness.
        var ruleWidth: CGFloat
        /// A table's header row, whose cells name the columns.
        var tableHeaderFont: Font
        /// Between one column of a table and the next, and between one row and the next.
        var tableColumnSpacing: CGFloat
        var tableRowSpacing: CGFloat
        /// The rule under a table's header row, and its thickness.
        var tableRule: Color = Theme.textMuted
        var tableRuleWidth: CGFloat
        /// The widest a cell is drawn where a table scrolls sideways (`codeOverflow`): a cell
        /// with more words than that wraps inside its column, so a sentence in a cell is not a
        /// line as long as the sentence.
        var tableCellMaxWidth: CGFloat
        /// The tallest an image in a reply is drawn: it is as wide as the column unless that
        /// would make it taller than this, and then it is this tall and narrower.
        var imageMaxHeight: CGFloat
        /// What `imageMaxHeight` is read in: tall enough to be a picture at all.
        static let imageHeights: ClosedRange<Double> = 24...4000
        /// The radius an image's corners are cut to.
        var imageCornerRadius: CGFloat
        /// What `tableCellMaxWidth` is read in: no narrower than a word, so a cell is never
        /// wrapped to a letter a line.
        static let cellWidths: ClosedRange<Double> = 40...2000
        /// A code block's outline breathing as the voice reaches it.
        var codePulse = Pulse()

        /// What a code block's outline does when the voice reaches it ("See code block N."): it
        /// breathes — from nothing to `width` points at `opacity` in `accent` and back to nothing,
        /// `cycle` seconds a breath, `cycles` breaths — eased the whole way (`level`), so it is a
        /// pulse and never a flash.
        struct Pulse: Equatable, Sendable {
            /// The outline's colour: the mind's own, which is Topo's voice.
            var accent: Color = Theme.primary
            /// The outline's width at the peak of a breath.
            var width: CGFloat = 2.5
            /// The outline's opacity at the peak of a breath.
            var opacity: Double = 0.8
            /// One breath, in seconds: slow enough to read as breathing and not as a flash.
            var cycle: Double = 1.5

            /// Two breaths: the spec's, and not the document's to change.
            static let cycles = 2

            /// The whole pulse, in seconds.
            var duration: Double { cycle * Double(Self.cycles) }

            /// How far into a breath the outline is `time` seconds into the pulse: 0 at rest — before
            /// it, at its end and after — and 1 at the peak of each breath, on a raised cosine, so it
            /// leaves nothing and comes back to nothing at no speed.
            func level(at time: Double) -> Double {
                guard cycle > 0, time.isFinite, time > 0, time < duration else { return 0 }
                return (1 - cos(2 * .pi * time / cycle)) / 2
            }
        }

        enum CodeOverflow: String, Equatable, Sendable, CaseIterable {
            case scroll, wrap
        }

        /// The font of a heading at `level`, the deepest three alike.
        func headingFont(_ level: Int) -> Font {
            switch level {
            case ...1: heading1Font
            case 2: heading2Font
            default: heading3Font
            }
        }

        init(_ screen: Screen = .current) {
            switch screen {
            case .watch:
                blockSpacing = 4
                listIndent = 10
                markerSpacing = 4
                heading1Font = .system(.headline)
                heading2Font = .system(.footnote).weight(.bold)
                heading3Font = .system(.footnote).weight(.semibold)
                codeFont = .system(.caption2)
                codeOverflow = .wrap
                quoteBarWidth = 2
                quoteIndent = 4
                ruleWidth = 1
                tableHeaderFont = .system(.footnote).weight(.semibold)
                tableColumnSpacing = 6
                tableRowSpacing = 3
                tableRuleWidth = 1
                tableCellMaxWidth = 120
                imageMaxHeight = 120
                imageCornerRadius = 6
                codeBlock = Enclosure(accent: Theme.textMuted, fillOpacity: 0.15, strokeWidth: 0,
                                      cornerRadius: 6, horizontalPadding: 6, verticalPadding: 4,
                                      surface: .flat)
            case .tv:
                blockSpacing = 14
                listIndent = 32
                markerSpacing = 10
                heading1Font = .system(.title2).weight(.bold)
                heading2Font = .system(.title3).weight(.bold)
                heading3Font = .system(.title3).weight(.semibold)
                codeFont = .system(.body)
                codeOverflow = .wrap
                quoteBarWidth = 4
                quoteIndent = 10
                ruleWidth = 2
                tableHeaderFont = .system(.body).weight(.semibold)
                tableColumnSpacing = 28
                tableRowSpacing = 10
                tableRuleWidth = 2
                tableCellMaxWidth = 600
                imageMaxHeight = 540
                imageCornerRadius = 12
                codeBlock = Enclosure(accent: Theme.textMuted, fillOpacity: 0.15, strokeWidth: 0,
                                      cornerRadius: 12, horizontalPadding: 20, verticalPadding: 14,
                                      surface: .flat)
            case .phone:
                blockSpacing = 8
                listIndent = 18
                markerSpacing = 6
                heading1Font = .system(.title3).weight(.bold)
                heading2Font = .system(.headline)
                heading3Font = .system(.subheadline).weight(.semibold)
                codeFont = .system(.callout)
                codeOverflow = .scroll
                quoteBarWidth = 3
                quoteIndent = 6
                ruleWidth = 1
                tableHeaderFont = .system(.body).weight(.semibold)
                tableColumnSpacing = 14
                tableRowSpacing = 6
                tableRuleWidth = 1
                tableCellMaxWidth = 260
                imageMaxHeight = 320
                imageCornerRadius = 8
                codeBlock = Enclosure(accent: Theme.textMuted, fillOpacity: 0.15, strokeWidth: 0,
                                      cornerRadius: 8, horizontalPadding: 10, verticalPadding: 8,
                                      surface: .flat)
            }
        }
    }

    /// What a turn's words are drawn on. The person's is an outline in their side's colour over
    /// a faint tint of the same, so it reads as an enclosure rather than a block of colour;
    /// Topo's is nothing at all. One type, so which side a turn is on is all the view decides.
    struct Enclosure: Equatable, Sendable {
        /// The outline, and the tint under it.
        var accent: Color
        /// The tint's alpha. The fill is a wash under the outline rather than a block of colour.
        var fillOpacity: Double
        var strokeWidth: CGFloat
        var cornerRadius: CGFloat
        var horizontalPadding: CGFloat
        var verticalPadding: CGFloat
        /// What sits under the tint.
        var surface: Surface

        /// Nothing is drawn around the words: no surface, no tint and no outline. The words are
        /// then all there is of the turn, so the room at the end of a short line is room.
        var drawsNothing: Bool { surface == .flat && fillOpacity == 0 && strokeWidth == 0 }

        /// The person's side. `primary` is the person's colour in the palette, the same one
        /// Topo's own voice wears; `secondary` is reserved for a turn a process put into the
        /// transcript.
        static func bubble(_ screen: Screen) -> Enclosure {
            let padding: (CGFloat, CGFloat)
            switch screen {
            case .watch: padding = (8, 6)
            case .tv: padding = (20, 14)
            case .phone: padding = (14, 10)
            }
            return Enclosure(accent: Theme.primary, fillOpacity: 0.12, strokeWidth: 1.5,
                             cornerRadius: 18, horizontalPadding: padding.0,
                             verticalPadding: padding.1, surface: .flat)
        }

        /// The draft's, which is the person's bubble in a colour of its own: the accent alone
        /// differs, so the row keeps its shape as the turn lands and only the colour changes.
        static func draft(_ screen: Screen, accent: Color) -> Enclosure {
            var enclosure = bubble(screen)
            enclosure.accent = accent
            return enclosure
        }

        /// Topo's side: no outline, no tint, no room taken around the words. The same on every
        /// screen, because there is nothing of it to size.
        static let plain = Enclosure(accent: .clear, fillOpacity: 0, strokeWidth: 0,
                                     cornerRadius: 0, horizontalPadding: 0, verticalPadding: 0,
                                     surface: .flat)
    }

    /// What a surface is made of. `flat` is the tint alone over whatever is behind it; the other
    /// two put one of the system's backdrops under it, `material` the thicker and `glass` the
    /// thinnest.
    enum Surface: String, Equatable, Sendable, CaseIterable {
        case glass, material, flat
    }

    /// A shadow, cast or cut: the same four values whichever way `StainedGlass` uses it.
    struct Shadow: Equatable, Sendable {
        var color: Color
        var radius: CGFloat
        var x: CGFloat = 0
        var y: CGFloat = 0
    }

    /// A cabochon cut from a photograph of a slice of agate (`agate` in the iOS asset
    /// catalogue): the stone itself under a cast that tints it, with the light cut into it from
    /// the top, a sheen off its face, a jeweller's bevel around a true circle and a shadow under
    /// it. The stone is the body, so a jewel of another colour is the same stone under another
    /// cast and never a second picture.
    ///
    /// The lengths are the ones the cut is made at rather than fractions of the disc, so the
    /// same slab read at 44pt and at 64pt is the same stone under a differently sized cut.
    struct Jewel: Equatable, Sendable {
        /// The disc the body is drawn from, by the name the asset catalogue gives it.
        var stone = "agate"
        /// Laid over the stone at `castOpacity`, in `castBlend`. Nothing at all by default: the
        /// stone was photographed in the colour the app is named for.
        var cast = Color.clear
        var castOpacity = 0.0
        /// How the cast meets the stone. `.hue` keeps the stone's own light and grain and takes
        /// only the hue of the cast, which is what a stone of another colour wants; `.normal` is
        /// a veil over it, which is what a stone that has to go pale wants, since a pale cast
        /// has no hue to give.
        var castBlend = BlendMode.hue

        /// Cut into the stone from the top, and the light caught under its lower edge.
        var bodyShade = Shadow(color: .black.opacity(0.45), radius: 5, y: 3)
        var bodyCatch = Shadow(color: .white.opacity(0.3), radius: 2, y: -2)

        /// The sheen off the top of the slab, and the shade off its foot.
        var sheenColor = Color.white
        var sheenShadeColor = Color.black
        var sheenOpacity = 0.35
        var sheenShadeOpacity = 0.15
        var sheenStart = UnitPoint(x: 0.3, y: 0)
        var sheenEnd = UnitPoint(x: 0.7, y: 1)

        /// The cut: a true circle with a bright bevel at the top and a dark one at the foot.
        /// The lit side of the edge is one colour at two opacities; the foot is the other.
        var bevelColor = Color.white
        var bevelShadeColor = Color.black
        var bevelWidth: CGFloat = 1.5
        var bevelHighlightOpacity = 0.8
        var bevelMidOpacity = 0.15
        var bevelShadeOpacity = 0.35

        /// What the jewel casts on what is behind it.
        var dropShadow = Shadow(color: .black.opacity(0.5), radius: 4, y: 3)
    }

    /// A mark pressed into the stone rather than laid on it. The cut is lit from above, as the
    /// stone is: the wall at the top of every stroke faces away from the light and goes dark,
    /// the wall at its foot catches it, and the floor of the cut is the stone itself a shade
    /// under the stone around it.
    ///
    /// One treatment for both marks, so what a look changes here it changes in the bar and in
    /// the well at once.
    struct Press: Equatable, Sendable {
        /// How wide a wall is, as a share of the jewel's diameter: 6px of a 512px stone, so a
        /// mark on the badge and a mark on the microphone are cut to the same proportion at
        /// their two sizes.
        var wall: CGFloat = 6.0 / 512
        /// The wall facing away from the light, at the top of a stroke, and the one at its foot
        /// that catches it.
        var shade = Color.black.opacity(0.62)
        var catchLight = Color.white.opacity(0.62)
        /// How far a wall is softened, as a share of its own width. A wall is a wall and not a
        /// smear: the only softening is the width of the cut itself, so this is a share of
        /// `wall` rather than a length of its own and a cut of any depth is softened in
        /// proportion.
        var soften = 0.35
        /// How much of the shade lies over the whole floor of the cut, which is what sets the
        /// floor under the stone around it.
        var floor = 0.3
    }

    /// The mark at the trailing edge of the navigation bar: a cabochon carrying the octopus,
    /// which is the way to the settings and, held, to the diagnostics.
    struct Badge: Equatable, Sendable {
        /// The toolbar control's own height, so the stone fills the item rather than floating
        /// in it, and the mark at a shade under it: the arms reach the bevel's inner edge, which
        /// is as big as the octopus goes before the cut runs out of wall to be cut against.
        var size: CGFloat = 44
        var markSize: CGFloat = 37.4
        /// The stone the octopus is cut into: the same slab under the colour of the other side
        /// of the conversation, so the bar's mark is not the microphone's.
        var jewel: Jewel = {
            var jewel = Jewel()
            jewel.cast = Theme.secondary
            jewel.castOpacity = 0.75
            return jewel
        }()
    }

    /// The sheet the badge opens.
    struct Settings: Equatable, Sendable {
        /// Its controls address Topo, so they take Topo's colour.
        var tint = Theme.primary
        /// A code the person types somewhere else, as the Connections screen shows GitHub's.
        var codeFont = Font.system(.title2, design: .monospaced)
        /// The side of the button a screen share is started from, the system's own.
        var broadcastButton: CGFloat = 44
        /// Topo holding GitHub's code up on a sign over the Connections page: points an art
        /// pixel, and the space between him and the line under him.
        var signScale: CGFloat = 1.5
        var signSpacing: CGFloat = 4
        /// The line under him while he holds the sign: what a tap on it does.
        var signFont = Font.footnote
        /// The largest a look document sets the line in, in points, and the most the line is
        /// drawn in at any text size: two lines of it, a style past that shrunk to fit, to a
        /// quarter at least.
        static let signFontLargest = 34.0
        static let signLineMost: CGFloat = 84
        static let signLineShrink: CGFloat = 0.25
        var signInk = Theme.textMuted
        /// How far the sign jumps at the tap, and how long the board says Copied after a copy,
        /// which at the foot of the page is also how long before GitHub's page opens over it.
        var copiedBump: CGFloat = 1.08
        var copiedPause: CGFloat = 0.9
        static let copiedPauseRange: ClosedRange<Double> = 0...3
        /// Topo over GitHub's page while it is up: points an art pixel, and how far under the top of
        /// the screen's safe area the top of his sign's board stands once he has swum there, which
        /// is below the browser's own bar, so its close button and the page's address stay in sight.
        var signOverPageScale: CGFloat = 1
        var signOverPageTop: CGFloat = 84
        static let signOverPageTopRange: ClosedRange<Double> = 80...400
        /// How fast he comes up from the foot of the screen to that place, in points a second.
        var signOverPageSpeed: CGFloat = 240
        static let signOverPageSpeedRange: ClosedRange<Double> = 60...2000
    }
    /// The lozenge under the transcript, a floating pane of glass in one of two forms. At rest it
    /// carries two flanks and, set into the middle of it, the microphone in its well. With the
    /// keyboard up it is one row: the well in its leading end, the control for everything else,
    /// the field the next turn is written in, and the send.
    ///
    /// The glass is what says the microphone is open, because the thumb that opened it covers
    /// the jewel: the pane takes the colour, the jewel goes pale, and the glow spills onto the
    /// transcript behind. So the open state is two values here — a tint and another `Jewel` —
    /// rather than a branch in the view.
    struct Composer: Equatable, Sendable {
        /// The share of the screen's width the glass takes at rest, and how far off the bottom
        /// it floats.
        var widthFraction: CGFloat = 0.8
        /// The share it takes as a row, which is no wider than the transcript's column
        /// (`transcript.maximumLineWidth`) either.
        var typingWidthFraction: CGFloat = 0.93
        var bottomPadding: CGFloat = 8
        /// The room inside the glass, and its corners.
        var horizontalInset: CGFloat = 16
        var verticalInset: CGFloat = 4
        var cornerRadius: CGFloat = 32
        /// Between a flank and the well. In the row, from the well's edge to the middle of the
        /// control beside it, and from the middle of the send to the pane's trailing end.
        var spacing: CGFloat = 25
        /// In the row, from the pane's leading end to the middle of the well: about half the
        /// short pane's height, so the well's bevel reads as the pane's own rounded end. The well
        /// is never drawn past the pane's end for it (`ComposerPlan.Columns`).
        var jewelInset: CGFloat = 27
        /// From the pane's leading edge to the axis of Topo's body where the look places him on
        /// the glass, as far as keeps his reach inside the transcript's width (`MascotPerch`).
        var perchInset: CGFloat = 44
        /// What the pane is made of.
        var surface: Surface = .glass
        /// The colour the pane takes while the microphone is open, and the alpha it takes it at.
        /// Clear otherwise: the same value at nothing, so the change is an animation and not a
        /// swap of one view for another.
        var tint = Theme.primary
        var tintOpacity = 0.55
        /// What the open glass spills onto the transcript behind it.
        var glow = Shadow(color: Theme.primary.opacity(0.7), radius: 28, y: 4)
        /// How long the pane takes to take the colour, and the flanks to go.
        var duration = 0.2

        /// How much of a pane the pane is: clear over the empty end of the transcript, glass
        /// where turns run under it. How far the content runs under the pane before it is a
        /// pane whole, and how long that takes.
        var presenceRise: CGFloat = 48
        var presenceDuration = 0.2

        /// The pane as a row: shorter, so the keyboard and the pane take less of the screen
        /// between them. The microphone is drawn at this share of its resting size — the
        /// well, the jewel in it and the mark cut into it, and the room above and below the well
        /// with them — so where the well is what sets the pane's height the pane is this share of
        /// its resting height, until what is written is taller. Read from a half to one, and the
        /// well is never drawn under `Well.pressable` for it (`ComposerGeometry`).
        /// The change has no time of its own: it is laid out in the keyboard's own transaction,
        /// so it takes the keyboard's curve and duration.
        var compactShare: CGFloat = 2.0 / 3

        var flank = Flank()
        var well = Well()
        var glyph = Glyph()

        /// How far above the transcript's end the way back to it is offered (`JumpToLatest`), in
        /// screens of the transcript's own visible height.
        var jumpScreens: CGFloat = 1

        /// The jewel while the microphone is open: the same stone under a milky veil, with less
        /// shade cut into it, so it reads pale under the thumb.
        var openJewel: Jewel = {
            var jewel = Jewel()
            jewel.cast = Color(red: 0.80, green: 0.92, blue: 0.93)
            jewel.castOpacity = 0.62
            jewel.castBlend = .normal
            jewel.bodyShade = Shadow(color: .black.opacity(0.2), radius: 5, y: 3)
            return jewel
        }()

        /// The jewel while a press would be refused: the colour drained out of it and the whole
        /// slab faded. The diagnostics `speech` row is what says why.
        var dimmedSaturation = 0.0
        var dimmedOpacity = 0.5

        /// A control at one end of the glass. Etched rather than drawn on: the glyph a shade
        /// under its ink, with a light catch below its lower edges and a dark one above, as a
        /// cut into the surface would have.
        struct Flank: Equatable, Sendable {
            var font: Font = .title2
            /// Topo's colour on clear glass; white once the glass itself has taken that colour,
            /// so a live control does not read as a dimmed one.
            var ink = Theme.primary
            var openInk = Color.white
            var etchOpacity = 0.9
            var etchLight = Shadow(color: .white.opacity(0.45), radius: 0.5, y: 0.8)
            var etchShade = Shadow(color: .black.opacity(0.35), radius: 0.5, y: -0.6)
            /// While the thumb is on the microphone the flanks go, keeping their space so the
            /// glass never changes size.
            var heldOpacity = 0.0
            /// The room a control takes in the row, which is what the field beside it stands
            /// clear of.
            var slot: CGFloat = 24
            /// The marks: everything else, and the way to the keyboard, on the glass; and in the
            /// navigation bar, replies read aloud and muted, and the model. SF Symbol names.
            var more = "plus"
            /// The marks of what the control for everything else offers: a file from the
            /// phone's file picker, a photo from the library and one taken with the camera. Drawn
            /// in the system's own menu, and the file's and the photo's beside the thing in the
            /// sheet (a capture is an image there), so only the names are the look's.
            var file = "doc"
            var photo = "photo"
            var camera = "camera"
            /// The way to share the screen, in the same menu.
            var screen = "rectangle.dashed.badge.record"
            var keyboard = "keyboard"
            /// The way back to the newest turn, beside the way to the keyboard at rest.
            var jump = "chevron.down"
            var speaking = "speaker.wave.2.fill"
            var muted = "speaker.slash.fill"
            /// The model's control, and the same control while the slider it opens is open.
            var models = "brain"
            var modelsOpen = "brain.fill"
        }

        /// The bore the jewel is set into: a dark floor, a deep shadow thrown from the lip, the
        /// hard line of the lip itself and the light caught under its far edge, inside a cut
        /// edge that runs dark at the top to bright at the foot.
        struct Well: Equatable, Sendable {
            /// The smallest the well is drawn under the keyboard: the system's minimum target.
            /// Not a field of the look, because it is the floor a look is not allowed under; a
            /// well a look makes smaller than this at rest is drawn at its own size and no smaller.
            static let pressable: CGFloat = 44

            var size: CGFloat = 72
            /// The jewel set into it, drawn no bigger than the well it is set into.
            var jewelSize: CGFloat = 64
            var floor = Color.black.opacity(0.28)
            var bore = Shadow(color: .black.opacity(0.7), radius: 7, y: 5)
            var lip = Shadow(color: .black.opacity(0.4), radius: 1, y: 1)
            var catchLight = Shadow(color: .white.opacity(0.18), radius: 2, y: -2)
            var edgeColors: [Color] = [.black.opacity(0.55), .black.opacity(0.1), .white.opacity(0.55)]
            var edgeWidth: CGFloat = 1
        }

        /// The mark on the jewel, which is cut into the stone rather than laid over it. What
        /// the cut is drawn with is `Look.press`; what is here is how big the mark is and what
        /// the open state casts on the floor of it.
        struct Glyph: Equatable, Sendable {
            var size: CGFloat = 26
            var weight: Font.Weight = .medium
            /// Topo's colour over the floor of the cut while the microphone is open: a mark cut
            /// into pale stone has no ink to flip.
            var openCast = Theme.primary.opacity(0.5)
        }
    }

    /// What each model the chat offers is called, by its family's alias: under its stop of the model slider, and
    /// in the notice while a turn is asked of it. Words and not ids: which model an alias reaches is
    /// Claude Code's to say.
    struct Mind: Equatable, Sendable {
        /// The longest a name may be, in characters: the notice and a stop of the slider hold a word.
        static let longest = 24

        var sonnet = "Sonnet"
        var opus = "Opus"
        var fable = "Fable"

        /// The name of the model `alias` names, or nil for one the chat does not offer.
        func name(_ alias: String) -> String? {
            switch alias {
            case "sonnet": sonnet
            case "opus": opus
            case "fable": fable
            default: nil
            }
        }
    }

    /// Topo over the chat: how big he is drawn, how much room he keeps from any word, how he
    /// goes from one gap to the next and how often he is drawn. His pixels and colours are the
    /// engine's (`Packages/TopoMascot`); where he stands is `MascotRoost`'s, from the chat's
    /// geometry and these.
    ///
    /// Each field is read in the range the document names (`LookDocument`), and `MascotRoost`
    /// takes what it is handed as it comes, so no value puts him over a word or the microphone.
    struct Mascot: Equatable, Sendable {
        /// Points to one of the engine's art pixels, scaled nearest-neighbour so pixels stay
        /// pixels: one, his original size, three device pixels an art pixel on a 3x screen.
        var scale: CGFloat = 1
        /// The room he keeps from every word, the row being written, the lines under the
        /// transcript, the composer's pane and the keyboard, in points, on every side of his
        /// picture; not from the transcript's own edges, where what he keeps is his reach
        /// (`MascotSprite.reach`), so the margin beside a reply holds him. A new roost within this of where he stands is not a move.
        var clearance: CGFloat = 8
        /// How far one stroke of his swim carries him at the cruise, in points (`MascotSwim`): a
        /// stroke takes 1.07 s, so a swim of a screen's height is a handful of snaps, and a short
        /// one a single one.
        var stride: CGFloat = 93
        /// How many times the cruise his strokes come in a hurry, covering the same ground: when
        /// anything is over him as a swim begins, for the shot he takes before the words stop,
        /// and for every swim the look places him by.
        var hurry: CGFloat = 1.7
        /// How long the chat's geometry has to hold still before he picks a new roost, in
        /// seconds: the transcript reports its geometry on every frame of a scroll, and he goes
        /// once it settles, not on every frame of it.
        var roamSettle = 0.6
        /// How long a frame of him is on the screen while he swims, in seconds: a sixtieth, the
        /// picture and where it is moved together, since a jet read at 24 is a jump.
        var swimInterval = 1.0 / 60
        /// How long a frame lasts while he wears a pose of a turn's (thinking, searching, building,
        /// writing, calendar), in seconds: a thirtieth.
        var workInterval = 1.0 / 30
        /// How long a frame of him is on the screen, in seconds, while he idles: a twenty-fourth,
        /// which is the slowest his motion reads as motion. The display gives the nearest rate it
        /// has in reach of it: a ProMotion screen draws him at 24 exactly, a 60 Hz one, which has
        /// no 24, at 20.
        var frameInterval = 1.0 / 24
        /// How long a frame lasts once he has rested, in seconds: a twelfth, half the frames of
        /// `frameInterval`, for the idle cycle of a Topo with nothing to do, his breathing, his
        /// blinking, his yoga and the corner. Never shorter than `frameInterval`: a rest is not
        /// faster than work.
        var restInterval = 1.0 / 12
        /// How long he has to have been at rest — idle, standing still, no finger on him —
        /// before his frames come at `restInterval`, in seconds. Anything he does brings its own
        /// rate back on the frame it is seen.
        var restAfter = 4.0
        /// Where he sits, as a policy: roaming the gaps the words leave, on the composer's glass,
        /// or pinned at `pin`. A drag on him writes `pinned` and the pin to this device's override
        /// (`Tuning`).
        var placement = Placement.roam
        /// Where his box's centre is put while he is `pinned`: a fraction across and down the
        /// transcript's frame carried down to the composer pane's foot (`MascotField.pinFrame`),
        /// with the keyboard down, 0 to 1 each, so a pin survives rotation and another screen.
        var pin = CGPoint(x: 0.85, y: 0.8)
        /// How a debug build draws his field over the chat when the settings sheet's Tuning section
        /// shows it: nothing a release build draws.
        var debug = Debug()

        /// The overlay of his field (`MascotFieldOverlay`): his box and, fainter, his reach, the room
        /// his box may stand in, every place the last decision weighed — the ones that clear the
        /// words filled — with the one it chose, and the words as he read them.
        struct Debug: Equatable, Sendable {
            var box = Color.red
            var reach = Color.red.opacity(0.35)
            var room = Color.blue.opacity(0.7)
            /// Every place weighed, outlined; one path, so where they overlap is no darker.
            var candidate = Color.orange.opacity(0.25)
            /// The places that clear the words, filled as one shape.
            var clearing = Color.green.opacity(0.18)
            var chosen = Color.green
            var words = Color.purple.opacity(0.3)
            /// The width of every outline but a candidate's, and a candidate's, in points.
            var lineWidth: CGFloat = 2
            var hairline: CGFloat = 0.5
        }

        /// The three places he can be.
        enum Placement: String, Equatable, Sendable, CaseIterable {
            /// In whatever gap the words leave him, never on the glass (`MascotRoost`).
            case roam
            /// On the composer's pane, standing on its top edge over its leading end, which is then
            /// drawn whole at every presence: a Topo on invisible glass is a Topo floating.
            case glass
            /// At `pin`, where a person put him; words and glass are not obstacles. The keyboard
            /// lifts him clear of itself only while it is up, and otherwise he moves only with the
            /// frame the pin is read in, a new pin, or a drag.
            case pinned
        }
    }

    /// The person's next turn: written in the glass's field while the pane is a row, and drawn at
    /// the end of the transcript otherwise, a caption the microphone is writing or the turn on its
    /// way. Both are set in the transcript's own type (`transcript.bodyFont`), and the row is
    /// drawn at the size the landed turn will be, because it is that turn before it is said: what
    /// is here is only what the field and the row have of their own.
    ///
    /// It is not a turn yet, and its three enclosures say so. A turn a process puts into the
    /// transcript is `secondary`, and so is the person's own turn while it is still being
    /// written; a turn on its way is `signal`, which is the palette's measured liveness, and one
    /// the line stopped on with something failed is red. The
    /// draft becomes a turn of the person's, in `bubble`'s primary, by landing in the log.
    struct Draft: Equatable, Sendable {
        /// What the words are drawn on while they are being written, and while the turn is on
        /// its way. Both are `bubble`'s enclosure with an accent of their own, so a look that
        /// changes the person's landed bubble leaves the draft alone and one that changes the
        /// draft leaves the bubble — and the row keeps its shape as the turn lands.
        var written: Enclosure
        var sending: Enclosure
        /// What the words of a turn the line stopped on are drawn on: something failed for the
        /// person, and nothing goes until the line goes again. The same shape again, in red.
        var failed: Enclosure
        /// The least width the field keeps in the glass, so the caret has somewhere to sit: the
        /// pane's own spacing yields before the field goes under it (`ComposerPlan.Columns`).
        var minimumWidth: CGFloat = 160
        /// Between the field and the control on each side of it, and between the row's bubble
        /// and the spinner beside it.
        var spacing: CGFloat = 8
        /// The room the send takes in the glass, and the spinner beside the row while the turn
        /// is on its way.
        var slot: CGFloat = 36
        /// The most lines the field grows to; past them its frame stops growing.
        var maximumLines = 5
        /// What `maximumLines` is read in.
        static let lines: ClosedRange<Int> = 1...20
        /// The send: its mark, an SF Symbol's name, its type, and its ink, which is the
        /// message's colour as the field's outline is.
        var sendSymbol = "paperplane"
        var sendFont: Font = .title2
        var sendInk = Theme.secondary
        /// What the send fades to with nothing to send, so an empty field's control says it is
        /// not to be pressed rather than being pressed and doing nothing.
        var sendRestingOpacity = 0.35
        /// The margin beside a turn on its way, in the slot: the resend that stands in for the
        /// spinner once the line stopped on the turn, and the cancel beside a turn that waits and
        /// can be taken back. Each an SF Symbol's name and its ink; one type for both.
        var resendSymbol = "arrow.clockwise.circle.fill"
        var resendInk = Color.red
        var cancelSymbol = "xmark.circle"
        var cancelInk = Theme.textMuted
        var marginFont: Font = .title2

        init(_ screen: Screen = .current) {
            written = .draft(screen, accent: Theme.secondary)
            sending = .draft(screen, accent: Theme.signal)
            failed = .draft(screen, accent: .red)
        }

        /// What a turn on its way is drawn on: `failed` once the line stopped on it with
        /// something failed, `sending` otherwise.
        func onItsWay(stopped: Bool) -> Enclosure {
            stopped ? failed : sending
        }
    }
}

extension Look {
    /// The mark, the spinner and the line under them that stand where the transcript will, until
    /// the first read of the log returns; and the first run's line under the transcript, which is
    /// set in the same font and ink.
    struct Reading: Equatable, Sendable {
        var markSize: CGFloat = 64
        var spacing: CGFloat = 12
        /// `look.json` sets it no larger than `largestFont`.
        var font: Font = .body
        static let largestFont: Double = 34
        var ink = Theme.textMuted
    }

    /// The work row (`WorkRow`): closed, one line of a glyph per step and the count of calls;
    /// open, a line per step; a line opened, that step in full.
    struct Work: Equatable, Sendable {
        /// Whether the row is drawn at all: off, no turn's work is drawn, scrolled to or kept
        /// in view, on this device or wherever the look says so (`work.shown`).
        var shown = true
        /// The closed line, and each step's line.
        var font: Font = .system(size: 11, weight: .medium, design: .monospaced)
        /// A glyph on the closed line.
        var glyphFont: Font = .system(size: 12)
        /// The chevron at the closed line's leading end.
        var chevronFont: Font = .system(size: 9, weight: .semibold)
        /// A step opened: its input, its result, a thought's text.
        var detailFont: Font = .system(size: 11, design: .monospaced)
        /// The heading over each part of a step opened.
        var headingFont: Font = .system(size: 9, weight: .semibold, design: .monospaced)
        var ink = Theme.textMuted
        /// A call that failed: its mark on the closed line, its heading and its cross.
        var failed = Color.red
        /// The rule down the leading edge of a step opened, and its "show all".
        var accent = Theme.textMuted
        /// Behind a step opened.
        var detailBackground = Theme.textMuted.opacity(0.08)
        var ruleWidth: CGFloat = 2
        var detailPadding: CGFloat = 8
        /// From the closed line to the lines under it, and between those lines.
        var spacing: CGFloat = 5
        /// How far the lines are set in from the closed line.
        var indent: CGFloat = 14
        /// Glyphs on the closed line before the rest are counted as "+n".
        var glyphsShown = 24
        /// How much of a step's part is drawn inline before "show all" opens it on a sheet.
        var inlineCharacters = 1_200
        var inlineLines = 18
        /// Between the closed line's glyphs; between a step line's glyph, words and outcome;
        /// between a part's heading and its text.
        var glyphSpacing: CGFloat = 4
        var lineSpacing: CGFloat = 6
        var headingSpacing: CGFloat = 3
        /// Between a reply's words and a row of the steps drawn between them (`TurnRow.Between`).
        var inlineSpacing: CGFloat = 8
        /// The side of the mark on a failed call's glyph.
        var failedMark: CGFloat = 4
        /// How long a depth takes to open or close, in seconds.
        var opening: Double = 0.18
    }

    /// The setup's meter: a thin bar for each part of an install still to come, one over the
    /// other, each with its mark at its leading end. It stands in the middle of the chat's bar,
    /// which is a fixed height, so `look.json` sets no size past what three bars of it leave of
    /// that height, and no width that takes the controls' or the badge's room: the ranges below
    /// are what `LookDocument` reads each in, and their largest come to no more than `tallest`
    /// and `widest`.
    struct Setup: Equatable, Sendable {
        /// Between two bars.
        var spacing: CGFloat = 3
        static let spacingRange: ClosedRange<Double> = 0...4
        /// Between a mark and its bar.
        var symbolSpacing: CGFloat = 6
        static let symbolSpacingRange: ClosedRange<Double> = 0...8
        /// A mark's side, which is also the height of its row.
        var symbolSize: CGFloat = 11
        static let symbolSizeRange: ClosedRange<Double> = 8...12
        var barWidth: CGFloat = 72
        static let barWidthRange: ClosedRange<Double> = 24...80
        var barHeight: CGFloat = 3
        static let barHeightRange: ClosedRange<Double> = 1...6
        /// The navigation bar's own height, which three rows stay inside.
        static let tallest: Double = 44
        /// The room between the model's control and the badge in the narrowest window the chat
        /// is laid out in, 320 points, less a margin at each end.
        static let widest: Double = 100
        /// A failure's words under the first-run question, no larger than `largestFont`.
        var troubleFont: Font = .footnote
        static let largestFont: Double = 20
        /// The bars are Topo's, so they take Topo's colour.
        var tint = Theme.primary
        /// What of a bar is still to come.
        var track = Theme.primary.opacity(0.25)
        /// A part that failed is drawn in the colour a failure is said in.
        var troubleInk = Theme.signal
    }

    /// The line and its handle where the Things and the chat meet, dragged to give one the other's room.
    struct Things: Equatable, Sendable {
        var dividerLength: CGFloat = 48
        var dividerThickness: CGFloat = 5
        /// How far across the handle answers a finger, which is wider than it is drawn.
        var dividerTouch: CGFloat = 44
        var dividerInk = Theme.textMuted
        /// The hairline the handle stands on.
        var dividerLine = Theme.border
    }

    /// The controls at the leading edge of the navigation bar, the mute and the model, each an
    /// item of the bar's own: drawn plainly in Topo's colour, and not etched, since the bar is
    /// not the glass. Their marks are `composer.flank`'s.
    struct Bar: Equatable, Sendable {
        /// `look.json` sets it no larger than `largestFont`.
        var font: Font = .body
        /// The largest `font` a document sets, in points: the bar is a fixed height and holds
        /// the two controls beside the notice and the badge, so past this they would leave it.
        static let largestFont: Double = 22
        var ink = Theme.primary
        var slider = Slider()

        /// The model slider: on a glass of its own that comes down from under the bar's leading
        /// edge while the model's control has it open, a stop for each model the chat offers,
        /// smallest at the leading end, with the model's name under its stop and a knob on the
        /// one chosen. Topo hangs under the knob, over the top of the transcript, so the head he
        /// wears is under the model that gives it him.
        struct Slider: Equatable, Sendable {
            /// The most room it takes of the screen's width; it is as narrow as the screen leaves
            /// it, and nothing of it is drawn outside its own frame.
            var width: CGFloat = 300
            /// Its own height, inside its glass.
            var height: CGFloat = 36
            /// Between it and the edge of its glass, on every side.
            var padding: CGFloat = 12
            /// Between the bar and its glass.
            var drop: CGFloat = 6
            /// From each of its ends to the first and last stop's centre, and never more than a
            /// quarter of its width.
            var inset: CGFloat = 26
            /// The line the stops are on, a stop's mark on it and the knob.
            var track: CGFloat = 3
            var stop: CGFloat = 6
            var knob: CGFloat = 14
            /// The line and the stops not chosen, as a share of the bar's ink, and the names of
            /// the models not chosen, which have to be read.
            var restOpacity = 0.35
            var restLabelOpacity = 0.7
            /// A model's name under its stop. `look.json` sets it no larger than `largestLabel`.
            var labelFont: Font = .caption2.weight(.semibold)
            static let largestLabel: Double = 14
            /// Between the line and the names.
            var labelSpacing: CGFloat = 3
        }
    }
}

private struct LookKey: EnvironmentKey {
    static var defaultValue: Look { Look() }
}

extension EnvironmentValues {
    /// The values every view draws with. Set it on a subtree to draw that subtree differently.
    var look: Look {
        get { self[LookKey.self] }
        set { self[LookKey.self] = newValue }
    }
}
