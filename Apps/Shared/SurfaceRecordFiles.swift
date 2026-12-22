// A device's copy of the slots and the slots' `Surface` records, both ways: what a write owed
// sends (`target`), and how a record is taken into the copy (`keep(record:)`). The phone, the
// watch and the hub keep the same layout (`SurfaceStore`) and judge with the same reader, so this
// is one piece of code on all three.
#if os(iOS) || os(watchOS) || os(macOS)
import Foundation
import TopoCore

extension SurfaceStore {
    // MARK: Writing a record

    /// What a save of `owed` over `read` writes, made from this copy of the slot as it is now
    /// (`SurfaceWrites.Compose`).
    ///
    /// - A whole slot is this copy's document and every image it holds, each read whole, or
    ///   nothing while one cannot be read (`later`); with no document here, the record is cleared,
    ///   since it mirrors the copy; and nothing where the record holds them already.
    /// - Parts are laid on the record's document as it is: each toggle named takes the state this
    ///   copy holds, each image named this copy's file, and a poll this copy's poll (or none), the
    ///   rest of the record kept, so a write another device made meanwhile stands. Parts with nothing to go on (no record, a
    ///   tombstone, a record's document this reader cannot take, a toggle that is no longer there,
    ///   or nothing that would change) write nothing; a copy here that cannot be read just now
    ///   leaves them owed (`later`).
    func target(slot: String, owed: SurfaceOwed, over read: SurfaceRecords.Read) -> SurfaceWrites.Target {
        switch owed {
        case .clear:
            return .clear
        case .whole:
            guard FileManager.default.fileExists(atPath: url(slot: slot).path) else { return .clear }
            guard let reading = self.read(slot: slot), reading.readable, let images = wholeImages(slot: slot) else { return .later }
            // Already on the record, as a pass gone round again finds its own save.
            if case .live(let surface, _) = read, surface.document == reading.document.text, surface.images == images { return .settled }
            return .save(document: reading.document.text, images: images, revision: reading.document.revision)
        case .parts(let toggles, let images, let poll):
            guard case .live(let surface, _) = read else {
                if case .unreadable = read { return .later }
                return .settled
            }
            let base = WidgetDocument.read(surface.document, from: .store)
            guard base.readable else { return .settled }
            var document = base.document
            // A copy that is there and cannot be read just now is not a copy with no toggles: the
            // parts wait for it, owed, rather than being settled with nothing laid on.
            let mine: WidgetDocument?
            if FileManager.default.fileExists(atPath: url(slot: slot).path) {
                guard let reading = self.read(slot: slot), reading.readable else { return .later }
                mine = reading.document
            } else {
                mine = nil
            }
            for toggle in toggles.sorted() {
                guard let own = mine?.controls[toggle], own.kind == .toggle, document.controls[toggle]?.kind == .toggle else { continue }
                document.families = document.families.mapValues { $0.settingOn(own.on, ofControl: toggle) }
            }
            if poll, let mine { document.poll = mine.poll }
            var pictures = surface.images
            for name in images.sorted() where FileManager.default.fileExists(atPath: image(slot: slot, name: name).path) {
                guard let png = imageData(slot: slot, name: name) else { return .later }
                pictures[name] = png
            }
            guard document != base.document || pictures != surface.images else { return .settled }
            return .save(document: document.text, images: pictures, revision: 0)
        }
    }

    /// Every image of the slot, each read whole; nil while one cannot be read.
    private func wholeImages(slot: String) -> [String: Data]? {
        var images: [String: Data] = [:]
        for name in imageNames(slot: slot) {
            guard let png = imageData(slot: slot, name: name) else { return nil }
            images[name] = png
        }
        return images
    }

    // MARK: Following a record

    enum Kept {
        /// `refused`: a document this device's reader cannot take at all, the copy left as it is.
        case changed, unchanged, refused, failed
    }

    /// Keeps `surface` as this copy of its slot, judged by this device's reader: the writer's
    /// judgement is not trusted. A document the reader cannot take at all keeps the copy as it is.
    /// The document is kept at the record's revision, the slot's one revision, so a tap drawn from
    /// it is judged against the same revision on every device (`keep`), and with `counting` this
    /// copy's own next revision is past it (`noteRevision`).
    ///
    /// A record `me` saved whose document is this copy's but for the revision is this device's
    /// own write come back, and is left as it is: a tap's run in flight was drawn at the copy's
    /// revision, which a rewrite to the record's would refuse.
    ///
    /// The images the new document names are written before it and the ones it no longer names
    /// taken away after it, so a write failing part-way leaves the copy's document with every
    /// image it names; an image kept under the same name may be the newer one until the retry.
    /// What `topo widget set` said of the slot here goes when another document takes its place.
    func keep(record surface: SurfaceRecord, me: String? = nil, counting: Bool = false) -> Kept {
        guard WidgetDocument.isSlot(surface.slot) else { return .unchanged }
        let reading = WidgetDocument.read(surface.document, from: .store)
        guard reading.readable else { return .refused }
        var document = reading.document
        let cached = read(slot: surface.slot)?.document
        let images = surface.images.filter { WidgetDocument.isName($0.key) }
        let sameImages = Set(imageNames(slot: surface.slot)) == Set(images.keys)
            && images.allSatisfy { imageData(slot: surface.slot, name: $0.key) == $0.value }
        if let me, surface.runner == me, let cached, sameImages {
            var own = document
            own.revision = cached.revision
            if own == cached {
                if counting { try? noteRevision(surface.revision, slot: surface.slot) }
                return .unchanged
            }
        }
        document.revision = surface.revision
        if cached == document, sameImages { return .unchanged }
        do {
            for (name, png) in images.sorted(by: { $0.key < $1.key })
            where imageData(slot: surface.slot, name: name) != png {
                try writeImage(png, slot: surface.slot, name: name)
            }
            try keep(document, slot: surface.slot)
            try keepImages(images, slot: surface.slot)
            if counting { try noteRevision(surface.revision, slot: surface.slot) }
            if cached.map({ var was = $0; was.revision = document.revision; return was != document }) ?? true,
               FileManager.default.fileExists(atPath: notesURL(slot: surface.slot).path) {
                try writeNotes([], slot: surface.slot)
            }
        } catch {
            return .failed
        }
        return .changed
    }

    /// Every record as one read found them (`SurfaceRecords.all`), made this copy: each slot a
    /// record holds kept (`keep(record:)`), and each slot the copy holds that no record does, or
    /// whose record is a tombstone, taken away. A slot this device owes a write is left as it is,
    /// since what it holds is newer than the record, and a record that cannot be read leaves the
    /// copy's slot as it was. The hub's way of following, read whole before each `topo widget`,
    /// since it draws nothing between them and keeps no feed. Answers whether every slot was
    /// made the record's, which a record, or a record's document, that cannot be read for a slot the copy lacks is not.
    @discardableResult
    func follow(all reads: [SurfaceRecords.Read], me: String, owes: (String) -> Bool) -> Bool {
        var whole = true
        var listed: Set<String> = []
        for read in reads {
            guard let slot = read.slot, WidgetDocument.isSlot(slot) else { continue }
            listed.insert(slot)
            guard !owes(slot) else { continue }
            switch read {
            case .live(let surface, _):
                if keep(record: surface, me: me, counting: true) == .failed { whole = false }
                // A document the copy refuses leaves it as it was, as an unreadable record does.
                if !slots().contains(slot) { whole = false }
            case .cleared, .none:
                if (try? remove(slot: slot)) == nil { whole = false }
            case .unreadable:
                // A slot the person has that this read could not take: the copy as it is, but not
                // the person's slots whole if the copy lacks it, since the limit and a clear of
                // every slot are counted over them.
                if !slots().contains(slot) { whole = false }
            }
        }
        for slot in slots() where !listed.contains(slot) && !owes(slot) {
            if (try? remove(slot: slot)) == nil { whole = false }
        }
        return whole
    }
}
#endif
