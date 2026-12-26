#if canImport(TopoTools) && (os(iOS) || os(macOS))
import Foundation
import TopoTools

/// What `topo activity example` prints, on the phone and on the hub.
enum ActivityExamples {
    static func text(now: Date) -> String {
        all(now: now).map { "\($0.label):\n\($0.json)" }.joined(separator: "\n")
    }

    static func all(now: Date) -> [(label: String, json: String)] {
        let soon = ToolDates.write(now.addingTimeInterval(25 * 60), in: TimeZone(identifier: "UTC")!)
        let tracker = """
        {"version": 1, "tint": "primary", "until": "\(soon)",
         "tracker": {"title": "macOS update on buddybox",
                     "steps": [{"label": "Check for update", "state": "done", "note": "26.1 → 26.2 available"},
                               {"label": "Download", "state": "running"}, "Install and restart", "Verify versions"],
                     "current": 1, "eta": \(Int(now.timeIntervalSince1970) + 1500)}}
        """
        let polled = """
        {"version": 1, "poll": "https://pane.example.ts.net/decisions/progress/b36e250e", "until": "\(soon)"}
        """
        let timer = """
        {"version": 1, "until": "\(soon)", "families": {
          "lockScreen": {"kind": "hstack", "children": [
            {"kind": "glyph", "symbol": "cup.and.saucer.fill", "size": 28, "colour": "primary"},
            {"kind": "vstack", "alignment": "leading", "children": [
              {"kind": "text", "text": "Tea", "style": "headline"},
              {"kind": "text", "date": "\(soon)", "dateStyle": "timer", "style": "title2", "design": "rounded"}]},
            {"kind": "button", "id": "poured", "label": "Poured", "action": {"kind": "turn", "say": "the tea is poured"}}]},
          "islandExpanded": {"kind": "hstack", "children": [
            {"kind": "text", "text": "Tea", "date": "\(soon)", "dateStyle": "timer", "style": "title3"},
            {"kind": "button", "id": "poured", "label": "Poured", "action": {"kind": "turn", "say": "the tea is poured"}}]},
          "islandCompactLeading": {"kind": "glyph", "symbol": "cup.and.saucer.fill", "size": 14, "colour": "primary"},
          "islandCompactTrailing": {"kind": "text", "date": "\(soon)", "dateStyle": "timer", "style": "caption"},
          "islandMinimal": {"kind": "glyph", "symbol": "cup.and.saucer.fill", "size": 14, "colour": "primary"}}}
        """
        return [("a tracker given whole", tracker), ("a tracker polled from the pane", polled), ("a countdown with a button, which needs no update and makes no sound (topo timer sounds)", timer)]
    }
}
#endif
