import Foundation
import TopoTools

/// A preview's tiles drawn and encoded, whichever tool asked (`topo widget preview`,
/// `topo activity preview`), and the one way its pictures are kept: files in the guest's home
/// (`PreviewFiles`), or for a hub's call the records named for it (`RemotePreview`).
struct PreviewPictures: Sendable {
    /// Each picture made: its surface, its PNG and its caption on one line.
    var drawn: [(surface: String, png: Data, caption: String)] = []
    /// The surfaces that drew nothing but their background, which make no picture.
    var blank: [String] = []
    /// The surfaces that could not be drawn or encoded.
    var undrawn: [String] = []

    @MainActor static func draw(_ tiles: [PreviewSheet.Tile], on canvas: PreviewSheet.Canvas) -> PreviewPictures {
        var made = PreviewPictures()
        for tile in tiles {
            switch PreviewSheet.draw(tile, on: canvas) {
            case .success(let png):
                made.drawn.append((tile.surface, png, PreviewSheet.layout(tile, on: canvas).caption.joined(separator: " | ")))
            case .failure(.blank):
                made.blank.append(tile.surface)
            case .failure(.unrendered):
                made.undrawn.append(tile.surface)
            }
        }
        return made
    }

    enum Kept {
        /// Where each picture went, in order: a path in the guest, or a record's name.
        case kept([String])
        case answered(ToolReply)
    }

    /// Keeps the pictures under `login`, the login the call carries, judged with nothing awaited
    /// between it and the first write; a call the tool service gave up on writes nothing either.
    func keep(slot: String, at date: Date, under home: URL, login: LoginLife.Epoch) async -> Kept {
        let written: PreviewWritten
        if let remote = RemotePreview.current {
            // A hub's call: the pictures go to records named for the call, and nothing into the guest's home.
            written = await remote.keep(drawn.map(\.png), login: login)
        } else {
            written = await MainActor.run {
                guard login.isCurrent else { return .ended }
                guard !Task.isCancelled else { return .givenUp }
                PreviewFiles.sweep(under: home)
                do {
                    return .paths(try PreviewFiles.write(drawn.map { ($0.surface, $0.png) }, slot: slot, at: date, under: home))
                } catch let failure as ToolFailure {
                    return .failed(failure.text)
                } catch {
                    return .failed(error.localizedDescription)
                }
            }
        }
        switch written {
        case .paths(let made): return .kept(made)
        case .ended: return .answered(.failed("topo: the login this call came from has ended; nothing was drawn\n"))
        case .givenUp: return .answered(PhoneTool.late)
        case .failed(let why): return .answered(.failed("topo: the pictures could not be written: \(why)\n"))
        }
    }

    /// One line a picture: where it went and its caption.
    func lines(_ places: [String]) -> [String] {
        zip(places, drawn).map { "\($0) | \($1.caption)" }
    }

    /// One line a surface with no picture.
    var missing: [String] {
        blank.map { "blank: \($0): preview drew nothing" } + undrawn.map { "blank: \($0): the picture could not be drawn" }
    }

    /// A preview's last line: a picture the mind only Reads is one the person never sees. A hub's
    /// call has none, since the hub puts its own under the paths it prints.
    static var closing: [String] { RemotePreview.current == nil ? [WidgetTool.showThem] : [] }
}
