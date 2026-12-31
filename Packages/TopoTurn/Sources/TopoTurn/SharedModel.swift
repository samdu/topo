import Foundation
import TopoCore

/// The conversation's model as this device holds it: a copy of the choice in the zone
/// (`ModelChoice`), kept in the defaults so it is drawn and asked before any read.
///
/// The record says what the model is. The copy wins over it only while it holds a choice the
/// person made here that the record has not been given yet (`isUnsaid`, kept between launches), so
/// a device whose copy is behind takes the record's and never writes its own over it.
@MainActor
public final class SharedModel {
    /// Where the copy is kept, as the family's alias (`ClaudeModel.rawValue`).
    public nonisolated static let key = "model"
    nonisolated static let unsaidKey = "model.unsaid"

    private let defaults: UserDefaults
    private let database: any RecordDatabase
    /// Counts what makes a read of the record begun earlier older than the copy: a choice made
    /// here, and one that has landed in the record.
    public private(set) var changes = 0
    /// The last save asked for; each waits for the one before it.
    private var saying: Task<Void, Never>?
    /// The saves asked for and not yet over.
    private var out = 0
    /// Whether a choice waits to be said with nothing saying it, for a caller that asks again on
    /// its own time.
    public var needsSaying: Bool { isUnsaid && out == 0 }

    public init(defaults: UserDefaults, database: any RecordDatabase) {
        self.defaults = defaults
        self.database = database
    }

    public var model: ClaudeModel { kept ?? .default }

    private var kept: ClaudeModel? { defaults.string(forKey: Self.key).flatMap(ClaudeModel.init(setting:)) }

    /// Whether the person chose here and the record has not been given it.
    public private(set) var isUnsaid: Bool {
        get { defaults.bool(forKey: Self.unsaidKey) }
        set { if newValue { defaults.set(true, forKey: Self.unsaidKey) } else { defaults.removeObject(forKey: Self.unsaidKey) } }
    }

    /// The person chose `model` on this device; `say(by:)` gives it to the others.
    public func choose(_ model: ClaudeModel) {
        changes += 1
        isUnsaid = true
        defaults.set(model.rawValue, forKey: Self.key)
    }

    /// Takes the choice `record` holds (nil: there is none), from a read begun when `changes` was
    /// `since`. True when the model changed. With no record at all, a setting kept here is the
    /// first choice there is, and is left to be said.
    @discardableResult
    public func take(_ record: Record?, since: Int) -> Bool {
        guard since == changes, !isUnsaid else { return false }
        guard let record else {
            if kept != nil { isUnsaid = true }
            return false
        }
        guard let said = ModelChoice.said(by: record), said != kept else { return false }
        let was = model
        defaults.set(said.rawValue, forKey: Self.key)
        return said != was
    }

    /// Makes the record say, by `device`, a choice made here, if there is one it has not been given. One that
    /// cannot be saved is marked and stays unsaid, for the next call.
    public func say(by device: DeviceID) async {
        let before = saying
        let task = Task {
            await before?.value
            guard isUnsaid else { return }
            let model = self.model, began = changes
            do {
                try await ModelChoice.say(model, by: device, to: database)
            } catch {
                Perf.mark("turn.model.unsaid")
                return
            }
            // Chosen again while the save was out: that choice is still to be said.
            guard began == changes else { return }
            changes += 1
            isUnsaid = false
        }
        saying = task
        out += 1
        await task.value
        out -= 1
    }
}
