import SwiftUI
import UIKit

/// The pictures a preview hands the mind (`topo widget preview`, docs/widgets.md, *Previews*): one
/// PNG a surface, the surface drawn at its true size through the extension's own presentation on a
/// canvas as wide as the chat's column, with a caption under it that names the surface, its size in
/// points, its appearance and what of it is approximate. The chat draws a reply's picture as wide
/// as the column and no taller than the look's `imageMaxHeight` (`ReplyImage`), so a canvas of
/// exactly that width and no taller is drawn at 1:1; a surface that would not fit is drawn smaller
/// on it, and its caption says by how much. Nothing here knows what a surface is: a tile is handed
/// its view, already the presentation, so an activity's regions are drawn the same way.
enum PreviewSheet {
    enum Appearance: String, Sendable, CaseIterable {
        case light, dark

        var scheme: ColorScheme { self == .dark ? .dark : .light }

        /// The phone's own, as its windows have it now; light where there is no window.
        @MainActor static var current: Appearance {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            return scene?.traitCollection.userInterfaceStyle == .dark ? .dark : .light
        }
    }

    /// What a picture is drawn into: the chat's column, the tallest it draws a picture, and the
    /// screen's scale, which the PNG is drawn at so the chat neither stretches nor blurs it.
    struct Canvas: Equatable, Sendable {
        var column: CGFloat
        var maxHeight: CGFloat
        var scale: CGFloat

        /// The phone's chat as the look draws a reply in a window `width` points wide: the
        /// transcript no wider than its widest line (`TranscriptView`), less its margins and the
        /// room kept beside Topo's turns. A look the person or the mind tuned may set the column
        /// otherwise.
        static func chat(screenWidth width: CGFloat, scale: CGFloat, look: Look = Look()) -> Canvas {
            let transcript = look.transcript
            let column = min(transcript.maximumLineWidth, width)
                - 2 * transcript.horizontalPadding - transcript.replyTrailingInset
            return Canvas(column: max(column, 1), maxHeight: look.markdown.imageMaxHeight, scale: scale)
        }

        /// This phone's chat as `look` lays it out, the look the chat wears (the vault's
        /// `look.json` read onto the compiled one): its window's width inside the safe area (a
        /// split screen's or a turned phone's), at the screen's scale.
        @MainActor static func phone(look: Look) -> Canvas {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
            let width = window.map { $0.bounds.width - $0.safeAreaInsets.left - $0.safeAreaInsets.right }
            return chat(screenWidth: width ?? scene?.screen.bounds.width ?? 393, scale: scene?.screen.scale ?? 3, look: look)
        }
    }

    /// One surface to draw.
    struct Tile {
        /// The surface's name in a file's name: letters alone (`systemSmall`, `lockScreen`).
        var surface: String
        /// What the caption calls it.
        var title: String
        /// Its true size, in points.
        var size: CGSize
        var appearance: Appearance
        /// What of the picture is not what the surface will show, each a few words.
        var approximate: [String]
        /// Anything else the caption says of it, before what is approximate.
        var notes: [String] = []
        /// What the caption says of the size where the tile holds more than one surface or is a
        /// region's bound; nil says `size`.
        var measure: String? = nil
        /// The surface as it is drawn, background included, at `size`.
        var view: AnyView
        /// The same surface with nothing drawn on its background: what `view` is when it draws
        /// nothing of its own.
        var ground: AnyView
    }

    /// Where a tile and its caption go on the canvas, in points.
    struct Layout: Equatable {
        var canvas: CGSize
        var tile: CGRect
        /// The tile's scale: 1 at its true size.
        var scale: CGFloat
        var caption: [String]
    }

    static let margin: CGFloat = 12
    static let captionGap: CGFloat = 6
    static let captionLine: CGFloat = 15
    static let captionFont = Font.system(size: 12)

    /// The caption's lines: the surface, its size, its appearance and the scale it is drawn at
    /// where that is not 1; then its notes and what is approximate.
    static func caption(_ tile: Tile, scale: CGFloat) -> [String] {
        let size = tile.measure ?? "\(points(tile.size.width))×\(points(tile.size.height)) pt"
        var first = "\(tile.title) · \(size) · \(tile.appearance.rawValue)"
        if scale < 1 { first += " · drawn at \(Int((scale * 100).rounded(.down)))%" }
        var lines = [first]
        if !tile.notes.isEmpty { lines.append(tile.notes.joined(separator: "; ")) }
        // One line each, so none is cut short at the caption's width.
        lines += tile.approximate.map { "approximate: " + $0 }
        return lines
    }

    /// The tile at its true size where it fits the column and the height the chat draws, and
    /// otherwise as large as fits, with the caption under it.
    static func layout(_ tile: Tile, on canvas: Canvas) -> Layout {
        let lines = caption(tile, scale: 1).count
        let captionHeight = CGFloat(lines) * captionLine
        let room = CGSize(width: canvas.column - 2 * margin, height: canvas.maxHeight - 2 * margin - captionGap - captionHeight)
        let scale = min(1, room.width / tile.size.width, room.height / tile.size.height)
        let drawn = CGSize(width: (tile.size.width * scale).rounded(.down), height: (tile.size.height * scale).rounded(.down))
        let height = margin + drawn.height + captionGap + captionHeight + margin
        return Layout(canvas: CGSize(width: canvas.column, height: height),
                      tile: CGRect(origin: CGPoint(x: margin, y: margin), size: drawn), scale: scale,
                      caption: caption(tile, scale: scale))
    }

    enum Failure: Error, Equatable {
        /// The surface drew nothing but its background.
        case blank
        /// The renderer made no picture, or it could not be encoded.
        case unrendered
    }

    /// The tile's picture as PNG bytes, or why there is none. A tile whose surface draws no ink
    /// of its own is `blank` and makes no picture.
    @MainActor static func draw(_ tile: Tile, on canvas: Canvas) -> Result<Data, Failure> {
        let size = tile.size
        guard let alone = image(of: tile.view.frame(width: size.width, height: size.height), scale: 1),
              let ground = image(of: tile.ground.frame(width: size.width, height: size.height), scale: 1) else {
            return .failure(.unrendered)
        }
        guard let inked = inked(alone, over: ground) else { return .failure(.unrendered) }
        if !inked { return .failure(.blank) }
        let layout = layout(tile, on: canvas)
        guard let picture = image(of: sheet(tile, layout), scale: canvas.scale) else { return .failure(.unrendered) }
        guard let png = UIImage(cgImage: picture).pngData() else { return .failure(.unrendered) }
        return .success(png)
    }

    /// The whole picture: the tile at its place and scale, its caption under it, on a backdrop
    /// that stands for the wallpaper.
    static func sheet(_ tile: Tile, _ layout: Layout) -> some View {
        VStack(alignment: .leading, spacing: captionGap) {
            tile.view
                .frame(width: tile.size.width, height: tile.size.height)
                .scaleEffect(layout.scale, anchor: .topLeading)
                .frame(width: layout.tile.width, height: layout.tile.height, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(layout.caption.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line)
                        .font(captionFont)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(height: captionLine, alignment: .leading)
                }
            }
            .foregroundStyle(tile.appearance == .dark ? Color.white.opacity(0.75) : Color.black.opacity(0.65))
        }
        .padding(margin)
        .frame(width: layout.canvas.width, height: layout.canvas.height, alignment: .topLeading)
        .background(backdrop(tile.appearance))
        .environment(\.colorScheme, tile.appearance.scheme)
    }

    /// What stands for the wallpaper behind a surface.
    static func backdrop(_ appearance: Appearance) -> Color {
        appearance == .dark ? Color(white: 0.08) : Color(white: 0.9)
    }

    @MainActor static func image(of view: some View, scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        return renderer.cgImage
    }

    /// Whether `image` differs anywhere from `ground`, its background drawn alone, by more than
    /// `inkTolerance` in a channel; nil when the two cannot be compared.
    static func inked(_ image: CGImage, over ground: CGImage) -> Bool? {
        let drawn = pixels(image), bare = pixels(ground)
        guard !drawn.isEmpty, drawn.count == bare.count else { return nil }
        for index in drawn.indices where abs(Int(drawn[index]) - Int(bare[index])) > inkTolerance { return true }
        return false
    }

    static func pixels(_ image: CGImage) -> [UInt8] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }

    static let inkTolerance = 8

    static func points(_ value: CGFloat) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}
