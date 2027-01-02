import Foundation
import Network
import TopoCore

/// The Bonjour service every Topo device advertises on the LAN. Its name is
/// the device ID, so a browse of the type is a roster of who is here.
public enum TopoService {
    public static let type = "_topo._tcp"
}

/// The wire form of the listeners: one line each way, over TCP on the probe's port and over the
/// nudge's TLS channel on its own (`NudgeTLS`). `hold <device> <epoch>` asks whether the listener
/// still holds that lease; `yes` or `no` answers, on either. `moved <device> <epoch> <mark>` says
/// the log moved, to the holder of that lease (`HubNudge`), and is taken on the channel alone: the
/// listener runs a pass and answers `read` when the pass that read after the nudge has ended, or
/// `no` at once when it holds no such lease, has no pass to run or has too many nudges waiting
/// already. On the probe's plain port every `moved` is answered `no` and runs nothing. `mark` is
/// one to sixteen letters or digits, the turn's mark (`Harness.turnMark`'s eight) for the marks on
/// both sides to be paired by, and nothing else. `moved <device> <epoch> <mark> stream` asks the
/// same and for the reply to the turn the mark names as the mind writes it: before `read`, a line
/// of JSON per `ReplyFrame`. Anything else, or silence, is no.
///
/// `coming <device> <epoch> <mark>` is a heads-up, also taken on the channel alone: a turn under
/// that mark is being saved now, for the holder of that lease. `ready` answers it when the
/// listener has a pass getting ready for the turn, `no` otherwise. On a connection answered
/// `ready` the phone's next line, once its save is answered, is `saved <device>/<sequence>` or
/// `saved <device>/<sequence> stream`, the turn's ref: from there it is the `moved` nudge of the
/// same lease and mark, answered as one. No line carries a word of the turn. On the plain port, and
/// as a connection's first line, `coming` and `saved` are answered `no` and run nothing.
/// `step <device> <epoch> <mark> <id>` asks the holder of that lease for one tool call in full of
/// the reply it streamed for the turn under that mark (`StepLine`), taken on the channel alone and
/// answered from what the hub keeps: `no` for a call it does not have (or the switch off), and
/// `busy` when every step's place is taken or the lookup ran past its bound.
///
/// `give <bytes>` and `fetch` move the conversation's own file (`SessionMove`), on the channel
/// alone, and name no lease: a phone gives its copy to a hub that does not hold it yet, and fetches
/// one from a hub it has just taken it from. After `give` come that many bytes of JSON, the
/// move's head; the hub answers a line of JSON, what it has of it already (`SessionHeld`), and the
/// phone sends `from <start>` and then the transcript from there on and each result the hub has
/// not, in the head's order, with nothing between them; `read` is the hub's answer once it is kept.
/// `fetch` is answered `head <bytes>`, that many of the head, and then the transcript and the
/// results the same way, whole. `no` is the answer to either at any point it is not taken.
enum ProbeWire {
    static func request(_ lease: Lease) -> Data {
        Data("hold \(lease.holder.rawValue) \(lease.epoch)\n".utf8)
    }

    static func nudge(_ lease: Lease, mark: String, stream: Bool = false) -> Data {
        Data("moved \(lease.holder.rawValue) \(lease.epoch) \(mark)\(stream ? " stream" : "")\n".utf8)
    }

    static func coming(_ lease: Lease, mark: String) -> Data {
        Data("coming \(lease.holder.rawValue) \(lease.epoch) \(mark)\n".utf8)
    }

    static func step(_ lease: Lease, mark: String, id: String) -> Data {
        Data("step \(lease.holder.rawValue) \(lease.epoch) \(mark) \(id)\n".utf8)
    }

    static func saved(_ ref: TurnRef, stream: Bool) -> Data {
        Data("saved \(ref.device.rawValue)/\(ref.sequence)\(stream ? " stream" : "")\n".utf8)
    }

    static func give(_ head: Int) -> Data { Data("give \(head)\n".utf8) }
    static let fetch = Data("fetch\n".utf8)
    static func head(_ bytes: Int) -> Data { Data("head \(bytes)\n".utf8) }
    static func from(_ start: Int) -> Data { Data("from \(start)\n".utf8) }

    /// The number after `word` on a line of those two alone, 0 to `most`.
    static func number(after word: String, in line: String, most: Int) -> Int? {
        let parts = line.split(separator: " ")
        guard parts.count == 2, parts[0] == word, let number = Int(parts[1]), (0...most).contains(number) else { return nil }
        return number
    }

    /// The longest head of a conversation's file, and what a hub says it has of one.
    static let headMost = 1 << 20

    enum Request: Equatable {
        case give(Int)
        case fetch
        case hold(DeviceID, Int64)
        case moved(DeviceID, Int64, mark: String, stream: Bool)
        case coming(DeviceID, Int64, mark: String)
        case saved(TurnRef, stream: Bool)
        case step(DeviceID, Int64, mark: String, id: String)
    }

    static func parse(_ line: String) -> Request? {
        let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        if parts == ["fetch"] { return .fetch }
        if let bytes = number(after: "give", in: parts.joined(separator: " "), most: headMost) { return .give(bytes) }
        if parts.count == 3, parts[0] == "hold", let epoch = Int64(parts[2]) {
            return .hold(DeviceID(String(parts[1])), epoch)
        }
        if (parts.count == 4 || (parts.count == 5 && parts[4] == "stream")), parts[0] == "moved",
           let epoch = Int64(parts[2]), isMark(parts[3]) {
            return .moved(DeviceID(String(parts[1])), epoch, mark: String(parts[3]), stream: parts.count == 5)
        }
        if parts.count == 4, parts[0] == "coming", let epoch = Int64(parts[2]), isMark(parts[3]) {
            return .coming(DeviceID(String(parts[1])), epoch, mark: String(parts[3]))
        }
        if parts.count == 5, parts[0] == "step", let epoch = Int64(parts[2]), isMark(parts[3]), StepLine.isID(parts[4]) {
            return .step(DeviceID(String(parts[1])), epoch, mark: String(parts[3]), id: String(parts[4]))
        }
        if (parts.count == 2 || (parts.count == 3 && parts[2] == "stream")), parts[0] == "saved", let ref = ref(parts[1]) {
            return .saved(ref, stream: parts.count == 3)
        }
        return nil
    }

    /// A turn's ref as a phone sends it: a device's name of one to 64 letters, digits and dashes,
    /// a slash, and a sequence number of 1 or more.
    static func ref(_ part: Substring) -> TurnRef? {
        guard let ref = TurnRef(parsing: String(part)), ref.sequence >= 1,
              (1...64).contains(ref.device.rawValue.count),
              ref.device.rawValue.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return ref
    }

    static func parseRequest(_ line: String) -> (DeviceID, Int64)? {
        guard case .hold(let device, let epoch)? = parse(line) else { return nil }
        return (device, epoch)
    }

    static func isMark(_ mark: Substring) -> Bool {
        (1...16).contains(mark.count) && mark.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static let yes = Data("yes\n".utf8)
    static let no = Data("no\n".utf8)
    static let read = Data("read\n".utf8)
    static let ready = Data("ready\n".utf8)
    /// A step the hub could not look up now (`LeaseProbeServer.stepsAtOnce`, `requestBound`).
    static let busy = Data("busy\n".utf8)

    struct LineTooLong: Error {}
}

/// Answers lease probes and advertises the device on the LAN, and takes the nudges of the devices
/// that hold the hub's key on a second listener, the channel (`NudgeKey`, `NudgeTLS`).
///
/// The answer comes from `holds`, which the owner points at its
/// `PrimaryLease`: true only for the lease it holds right now, epoch
/// included, so a device that restarted or lost the lease says no and the
/// asker claims. The probe's listener does both of the first jobs: it is the endpoint the lease
/// record names, and its Bonjour registration is the device's presence. The channel's listener
/// is on a port of its own, which the key's record names, and is not advertised.
public actor LeaseProbeServer {
    public typealias Holds = @Sendable (DeviceID, Int64) async -> Bool
    /// A nudge for the lease `device` at `epoch`, with its mark: true once a pass that read the
    /// log after it has ended, false at once when there is none to run (no such lease held, the
    /// mind not answering). Waited for as long as the pass runs, up to `nudgeBound`. With a
    /// `stream`, the nudge asked for its turn's reply as it is written: each frame handed to it is
    /// sent down the connection at once, in the order handed, ahead of the answer. It never waits
    /// on the phone, so a slow or gone one holds up nothing of the mind's. Only a nudge that came
    /// over the channel is handed here.
    public typealias Nudged = @Sendable (DeviceID, Int64, String, _ stream: (@Sendable (ReplyFrame) -> Void)?) async -> Bool
    /// A heads-up for the lease `device` at `epoch`, with the turn's mark: a ticket when the owner
    /// has a pass getting ready for the turn, nil at once when it has not. The listener tells the
    /// ticket the turn's ref when the phone's `saved` line comes, and that the heads-up has ended
    /// on every other way out: the bound passed, the connection closed, a line that is not one.
    public typealias Coming = @Sendable (DeviceID, Int64, String) async -> ComingTicket?
    /// One tool call in full for the lease `device` at `epoch`, of the reply to the turn under the
    /// mark, by the call's id: what the owner keeps, or nil. Answered from memory, never by
    /// asking the mind for anything; only a request that came over the channel is handed here.
    public typealias Stepped = @Sendable (DeviceID, Int64, String, String) async -> StepContent?

    /// The conversation's own file, to and from the owner: only a request that came over the channel
    /// is handed here.
    public struct Sessions: Sendable {
        /// What is here of the one a phone would give; nil when none is taken.
        public var held: @Sendable (SessionMove.Head) async -> SessionHeld?
        /// `SessionShelf.keep(_:from:rest:results:)`.
        public var keep: @Sendable (SessionMove.Head, Int, Data, [Data]) async -> Bool
        /// This mind's own, with no key or token in it; nil when it has none to give now.
        public var fetch: @Sendable () async -> SessionMove?
        public init(held: @escaping @Sendable (SessionMove.Head) async -> SessionHeld?,
                    keep: @escaping @Sendable (SessionMove.Head, Int, Data, [Data]) async -> Bool,
                    fetch: @escaping @Sendable () async -> SessionMove?) {
            (self.held, self.keep, self.fetch) = (held, keep, fetch)
        }
    }

    /// What the listener tells the pass getting ready for a heads-up's turn: one of the two, once.
    public struct ComingTicket: Sendable {
        public var saved: @Sendable (TurnRef) -> Void
        public var ended: @Sendable () -> Void
        public init(saved: @escaping @Sendable (TurnRef) -> Void, ended: @escaping @Sendable () -> Void) {
            self.saved = saved
            self.ended = ended
        }
    }

    /// The most nudges answered at once. One more is answered `no` with no pass asked: as many as
    /// this already wait for a pass that will read after them, and a pass's end answers them all.
    public static let nudgesAtOnce = 8
    /// The most `step` requests answered at once, apart from the nudges' places: one more is
    /// answered `busy`, which the phone may ask again.
    public static let stepsAtOnce = 4
    /// The most `give` and `fetch` requests answered at once: each can hold a whole conversation.
    public static let sessionsAtOnce = 2
    /// How long one is given from its first line to its end.
    public static let sessionBound: TimeInterval = 120
    /// How long a step's answer is given to be sent once found, apart from the lookup's
    /// `requestBound`: 96K characters at most, which the LAN carries in milliseconds.
    public static let stepSendBound: TimeInterval = 5
    /// How long a nudge is held for its pass's end before it is answered `no`: a pass is a model's
    /// whole turn, and the phone gives up waiting after `HubNudge.answerBound` anyway.
    public static let nudgeBound: TimeInterval = 600
    /// How long a connection is given to say its one line, the channel's handshake included.
    public static let requestBound: TimeInterval = 5
    /// The longest line of a streamed reply this sends: a quarter of what the phone reads
    /// (`HubNudge.frameMaximum`), so a line is never near it however the reader's buffer runs.
    /// Words handed in one frame past it (a follower's catch-up, one long delta) go as several.
    static let frameLine = HubNudge.frameMaximum / 4

    private let listener: NWListener
    private let channel: NWListener?
    private let holds: Holds
    private let nudged: Nudged?
    private let coming: Coming?
    private let stepped: Stepped?
    /// Whether a step may be answered, read before the lookup and before each line sent: the
    /// owner's switch.
    private let stepsAllowed: @Sendable () -> Bool
    private var stepping = 0
    private let sessions: Sessions?
    private var moving = 0
    /// Nudges waiting for their pass, heads-ups waiting for their `saved` line among them: one
    /// place each, from the first line to the answer.
    private var nudging = 0
    public private(set) var port: UInt16?
    /// The channel's port once bound, or nil with no key.
    public private(set) var securePort: UInt16?
    /// Connections to the channel whose handshake did not finish within `requestBound` or agreed
    /// anything but the channel's version and suite, since the listener was made: a count, and
    /// nothing of who they were.
    public private(set) var handshakesFailed = 0
    /// The most connections held at once that have not yet said a whole first line (on the
    /// channel, not yet finished the handshake either): one more is closed as it arrives. Both
    /// ports can be reached from outside the house, and each such connection holds a task, a
    /// queue and a descriptor for up to `requestBound`. The probe's port and the channel's count
    /// apart, so connections to the open port take no place from a phone with the key.
    public static let unprovenAtOnce = 32
    private var unproven: [Bool: Int] = [:]
    /// Connections closed as they arrived because `unprovenAtOnce` were already held.
    public private(set) var turnedAway = 0

    /// - Parameters:
    ///   - advertising: the device ID to register under `TopoService.type`,
    ///     or nil to listen without advertising.
    ///   - port: 0 picks a free one.
    ///   - key: the hub's key, for the channel's listener on a free port of its own; nil, no
    ///     channel, and so no nudge is taken.
    public init(advertising device: DeviceID?, port: UInt16 = 0, key: NudgeKey? = nil,
                holds: @escaping Holds, nudged: Nudged? = nil, coming: Coming? = nil, stepped: Stepped? = nil,
                stepsAllowed: @escaping @Sendable () -> Bool = { true }, sessions: Sessions? = nil) throws {
        try self.init(advertising: device, port: port, key: key, suites: [NudgeTLS.suite], holds: holds, nudged: nudged,
                      coming: coming, stepped: stepped, stepsAllowed: stepsAllowed, sessions: sessions)
    }

    /// `suites` is what the channel's listener offers: the one suite but in the suites, which see
    /// a listener that agrees to another refused.
    init(advertising device: DeviceID?, port: UInt16 = 0, key: NudgeKey?, suites: [UInt16],
         holds: @escaping Holds, nudged: Nudged? = nil, coming: Coming? = nil, stepped: Stepped? = nil,
         stepsAllowed: @escaping @Sendable () -> Bool = { true }, sessions: Sessions? = nil) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        if let device {
            listener.service = NWListener.Service(name: device.rawValue, type: TopoService.type)
        }
        self.listener = listener
        self.channel = try key.map { try NWListener(using: NudgeTLS.parameters($0, suites: suites), on: .any) }
        self.holds = holds
        self.nudged = nudged
        self.coming = coming
        self.stepped = stepped
        self.stepsAllowed = stepsAllowed
        self.sessions = sessions
    }

    /// Starts listening, the channel too. Returns the probe's port once both are bound.
    public func start() async throws -> UInt16 {
        if let port { return port }
        let bound = try await Self.bind(listener, label: "zone.hexagon.topo.link.listener") { [weak self] connection in
            guard let self else { connection.cancel(); return }
            Task { await self.serve(connection, secure: false) }
        }
        if let channel {
            securePort = try await Self.bind(channel, label: "zone.hexagon.topo.link.channel") { [weak self] connection in
                guard let self else { connection.cancel(); return }
                Task { await self.serve(connection, secure: true) }
            }
        }
        port = bound
        return bound
    }

    public func stop() {
        listener.cancel()
        channel?.cancel()
        port = nil
        securePort = nil
    }

    private static func bind(_ listener: NWListener, label: String,
                             serve: @escaping @Sendable (NWConnection) -> Void) async throws -> UInt16 {
        let box = OneShot<UInt16>()
        listener.newConnectionHandler = serve
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: box.resume(.success(listener?.port?.rawValue ?? 0))
            case .failed(let error): box.resume(.failure(error))
            case .cancelled: box.resume(.failure(CancellationError()))
            default: break
            }
        }
        listener.start(queue: DispatchQueue(label: label))
        return try await box.value()
    }

    private func serve(_ connection: NWConnection, secure: Bool) async {
        guard unproven[secure, default: 0] < Self.unprovenAtOnce else {
            turnedAway += 1
            connection.cancel()
            return
        }
        unproven[secure, default: 0] += 1
        var counted = true
        defer { if counted { unproven[secure, default: 0] -= 1 } }
        let ready = connection.startReady(queue: DispatchQueue(label: "zone.hexagon.topo.link.serve"))
        defer { connection.cancel() }
        // The channel's handshake, within the request's bound: a connection without the key never
        // gets past it, and one whose handshake agreed anything but the channel's version and suite
        // is dropped before a byte of it is read.
        if secure {
            guard await Self.within(Self.requestBound, { try await ready.value() }) != nil,
                  NudgeTLS.agreed(connection) else {
                handshakesFailed += 1
                Perf.mark("hub.channel.handshakeFailed n=\(handshakesFailed)")
                return
            }
        }
        // A connection that says nothing is closed at the bound, so nothing on the network holds
        // a serving task open by connecting. Its lines are read as lines, so a second one sent
        // close behind the first is not lost with the first one's read.
        let lines = NWConnection.Lines(connection)
        let request = await Self.within(Self.requestBound) { try await lines.next(maximum: 256) }
        guard let line = request ?? nil, let parsed = ProbeWire.parse(line) else {
            try? await connection.send(ProbeWire.no)
            return
        }
        // It has said its line: what it asks for has places of its own (`nudgesAtOnce`, `stepsAtOnce`).
        counted = false
        unproven[secure, default: 0] -= 1
        switch parsed {
        case .hold(let device, let epoch):
            let answer = await holds(device, epoch)
            try? await connection.send(answer ? ProbeWire.yes : ProbeWire.no)
        case .moved(let device, let epoch, let mark, let stream):
            // A nudge in the clear is nobody's: answered no, and nothing runs.
            guard secure, nudged != nil, nudging < Self.nudgesAtOnce else {
                try? await connection.send(ProbeWire.no)
                return
            }
            nudging += 1
            await nudge(connection, device, epoch, mark, stream: stream)
            nudging -= 1
        case .coming(let device, let epoch, let mark):
            // A heads-up in the clear is nobody's too. One that is taken holds its place from here
            // to the nudge's answer, so heads-ups count against the nudges' places.
            guard secure, nudged != nil, let coming, nudging < Self.nudgesAtOnce else {
                try? await connection.send(ProbeWire.no)
                return
            }
            nudging += 1
            defer { nudging -= 1 }
            guard let ticket = await coming(device, epoch, mark) else {
                try? await connection.send(ProbeWire.no)
                return
            }
            guard (try? await connection.send(ProbeWire.ready)) != nil else {
                ticket.ended()
                return
            }
            // The phone's next line comes once its save is answered, within the request's bound.
            let next = await Self.within(Self.requestBound) { try await lines.next(maximum: 256) }
            guard let next = next ?? nil, case .saved(let ref, let stream)? = ProbeWire.parse(next) else {
                ticket.ended()
                try? await connection.send(ProbeWire.no)
                return
            }
            ticket.saved(ref)
            await nudge(connection, device, epoch, mark, stream: stream)
        case .saved:
            try? await connection.send(ProbeWire.no)
        case .give, .fetch:
            guard secure, let sessions, moving < Self.sessionsAtOnce else {
                try? await connection.send(ProbeWire.no)
                return
            }
            moving += 1
            defer { moving -= 1 }
            let done = await Self.within(Self.sessionBound) {
                switch parsed {
                case .give(let bytes): try await Self.take(bytes, from: connection, lines, into: sessions)
                default: try await Self.hand(sessions.fetch(), to: connection)
                }
                return true
            }
            if done != true { connection.forceCancel() }
        case .step(let device, let epoch, let mark, let id):
            // A step in the clear is nobody's. One that is taken has a place of its own, apart
            // from the nudges': with all of them taken, or a lookup past the request's bound, the
            // hub is busy, which the phone may ask again; `no` is a step the hub does not have.
            guard secure, let stepped, stepsAllowed() else {
                try? await connection.send(ProbeWire.no)
                return
            }
            guard stepping < Self.stepsAtOnce else {
                try? await connection.send(ProbeWire.busy)
                return
            }
            stepping += 1
            defer { stepping -= 1 }
            guard let found = await Self.within(Self.requestBound, { await stepped(device, epoch, mark, id) }) else {
                try? await connection.send(ProbeWire.busy)
                return
            }
            guard let step = found else {
                try? await connection.send(ProbeWire.no)
                return
            }
            // The switch is read again before each line, and the whole answer has a bound of its
            // own: a phone that reads slowly is closed on, holding nothing of the hub's.
            let lines = StepLine.lines(for: step, within: Self.frameLine)
            let allowed = stepsAllowed
            let sent = await Self.within(Self.stepSendBound) {
                for line in lines {
                    guard allowed() else { return false }
                    try await connection.send(line)
                }
                return true
            }
            // Cut short (the switch turned off, the bound run out): what is buffered is dropped,
            // not sent after.
            if sent != true { connection.forceCancel() }
        }
    }

    private static func take(_ bytes: Int, from connection: NWConnection, _ lines: NWConnection.Lines, into sessions: Sessions) async throws {
        let head = try? JSONDecoder().decode(SessionMove.Head.self, from: try await lines.bytes(bytes))
        guard let head, head.isSound, let held = await sessions.held(head) else { return try await connection.send(ProbeWire.no) }
        try await connection.send(JSONEncoder().encode(held) + Data("\n".utf8))
        guard let line = try await lines.next(maximum: 256),
              let start = ProbeWire.number(after: "from", in: line, most: head.transcript.bytes) else { return try await connection.send(ProbeWire.no) }
        let rest = try await lines.bytes(head.transcript.bytes - start)
        var results: [Data] = []
        for file in head.results where !held.results.contains(file.digest) { results.append(try await lines.bytes(file.bytes)) }
        try await connection.send(await sessions.keep(head, start, rest, results) ? ProbeWire.read : ProbeWire.no)
    }

    private static func hand(_ move: SessionMove?, to connection: NWConnection) async throws {
        guard let move, let head = try? JSONEncoder().encode(move.head), head.count <= ProbeWire.headMost else { return try await connection.send(ProbeWire.no) }
        try await connection.send(ProbeWire.head(head.count) + head)
        for data in [move.transcript] + move.results { try await connection.sendAll(data) }
    }

    /// The nudge `moved` and a heads-up's `saved` line both are: handed to the owner, with the
    /// reply's frames sent down the connection when it asked for them, then answered.
    private func nudge(_ connection: NWConnection, _ device: DeviceID, _ epoch: Int64, _ mark: String, stream: Bool) async {
        guard let nudged else { return }
        // Sent as handed: NWConnection sends in the order its sends are called, and the
        // answer below is sent after the last frame, once the pass has ended.
        var frames: (@Sendable (ReplyFrame) -> Void)?
        if stream {
            frames = { @Sendable frame in
                for line in frame.lines(within: Self.frameLine) { connection.send(content: line, completion: .idempotent) }
            }
        }
        let handed = frames
        let read = await Self.within(Self.nudgeBound) { await nudged(device, epoch, mark, handed) }
        try? await connection.send(read == true ? ProbeWire.read : ProbeWire.no)
    }

    /// `work`'s answer, or nil once `seconds` pass first (or it throws); `work` is left to end on
    /// its own.
    static func within<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async -> T? {
        let box = OneShot<T?>()
        let running = Task { box.resume(.success(try? await work())) }
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            box.resume(.success(nil))
        }
        let answer = (try? await box.value()) ?? nil
        timer.cancel()
        _ = running
        return answer
    }
}

/// Probes a lease holder over TCP at the `host:port` its lease names.
///
/// True only when the holder is reached within the timeout and answers
/// `yes` to this lease. A closed port, a timeout, a refusal or garbage is
/// false, which is what makes the asker claim.
public struct SocketLeaseProbe: LeaseProbe {
    public var timeout: TimeInterval

    public init(timeout: TimeInterval = 2) {
        self.timeout = timeout
    }

    public func confirms(_ lease: Lease) async -> Bool {
        guard let endpoint = lease.endpoint, let (host, port) = Self.parse(endpoint) else { return false }
        let connection = NWConnection(host: host, port: port, using: .tcp)
        // The deadline cancels the connection, which fails whichever step is
        // pending; nothing here waits on anything the cancel cannot reach.
        let deadline = Task { [timeout] in
            try? await Task.sleep(for: .seconds(timeout))
            connection.cancel()
        }
        defer {
            deadline.cancel()
            connection.cancel()
        }
        guard (try? await connection.startAndWaitUntilReady(queue: DispatchQueue(label: "zone.hexagon.topo.link.probe"))) != nil,
              (try? await connection.send(ProbeWire.request(lease))) != nil,
              let line = try? await connection.readLine(maximum: 16) else { return false }
        return line.trimmingCharacters(in: .whitespacesAndNewlines) == "yes"
    }

    /// `host:port` or `[v6]:port`.
    static func parse(_ endpoint: String) -> (NWEndpoint.Host, NWEndpoint.Port)? {
        guard let colon = endpoint.lastIndex(of: ":"),
              let number = UInt16(endpoint[endpoint.index(after: colon)...]),
              let port = NWEndpoint.Port(rawValue: number) else { return nil }
        var host = String(endpoint[..<colon])
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty else { return nil }
        return (NWEndpoint.Host(host), port)
    }
}

extension NWConnection {
    /// Starts the connection on `queue` and returns what it comes to: ready, or why not. The state
    /// handler is set before `start`, because it hears only the changes made after it is set and a
    /// change already queued for the connection's callouts when it is set reaches nobody: set any
    /// later, a handshake that a loaded host finishes first leaves the wait to its caller's bound.
    func startReady(queue: DispatchQueue) -> OneShot<Void> {
        let box = OneShot<Void>()
        stateUpdateHandler = { state in
            switch state {
            case .ready: box.resume(.success(()))
            case .failed(let error): box.resume(.failure(error))
            // A refused or unroutable connection waits for the network to
            // change rather than failing; for a probe that is a no.
            case .waiting(let error): box.resume(.failure(error))
            case .cancelled: box.resume(.failure(CancellationError()))
            default: break
            }
        }
        start(queue: queue)
        return box
    }

    /// Starts the connection on `queue` and waits for it to be ready (`startReady`).
    func startAndWaitUntilReady(queue: DispatchQueue) async throws {
        try await startReady(queue: queue).value()
    }

    func send(_ data: Data) async throws {
        let box = OneShot<Void>()
        send(content: data, completion: .contentProcessed { error in
            if let error { box.resume(.failure(error)) } else { box.resume(.success(())) }
        })
        try await box.value()
    }

    /// The lines of the connection one at a time, however TCP splits or joins them.
    final class Lines: @unchecked Sendable {
        private let connection: NWConnection
        private var buffer = Data()
        private var ended = false
        init(_ connection: NWConnection) { self.connection = connection }

        /// The next line without its newline, or nil at the end of the stream; a line longer than
        /// `maximum` bytes throws. Called from one task at a time.
        func next(maximum: Int) async throws -> String? {
            while true {
                if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                    buffer = Data(buffer[buffer.index(after: newline)...])
                    return line
                }
                if ended {
                    guard !buffer.isEmpty else { return nil }
                    defer { buffer = Data() }
                    return String(decoding: buffer, as: UTF8.self)
                }
                guard buffer.count < maximum else { throw ProbeWire.LineTooLong() }
                let (chunk, complete) = try await connection.receiveSome(maximum: 65_536)
                if let chunk { buffer.append(chunk) }
                if complete { ended = true }
            }
        }

        /// The next `count` bytes, as they are; one short of them throws.
        func bytes(_ count: Int) async throws -> Data {
            var all = Data(buffer.prefix(count))
            buffer = Data(buffer.dropFirst(count))
            while all.count < count {
                guard !ended else { throw ProbeWire.LineTooLong() }
                let (chunk, complete) = try await connection.receiveSome(maximum: min(count - all.count, 1 << 18))
                if let chunk { all.append(chunk) }
                if complete { ended = true }
            }
            return all
        }
    }

    /// Sends `data` in pieces, each once the one before it is taken, so a slow reader holds one of
    /// them in this process's buffers and not the whole.
    func sendAll(_ data: Data) async throws {
        var from = data.startIndex
        while from < data.endIndex {
            let to = data.index(from, offsetBy: 1 << 18, limitedBy: data.endIndex) ?? data.endIndex
            try await send(Data(data[from..<to]))
            from = to
        }
    }

    /// Reads until a newline, the end of the stream, or `maximum` bytes,
    /// however TCP splits it, and returns the line without its newline.
    func readLine(maximum: Int) async throws -> String {
        var buffer = Data()
        while true {
            if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                return String(decoding: buffer[..<newline], as: UTF8.self)
            }
            guard buffer.count < maximum else { throw ProbeWire.LineTooLong() }
            let (chunk, complete) = try await receiveSome(maximum: maximum - buffer.count)
            if let chunk { buffer.append(chunk) }
            // The end of the stream may arrive with the newline; the newline wins.
            if complete, !buffer.contains(UInt8(ascii: "\n")) {
                return String(decoding: buffer, as: UTF8.self)
            }
        }
    }

    fileprivate func receiveSome(maximum: Int) async throws -> (Data?, Bool) {
        let box = OneShot<ReceivedChunk>()
        receive(minimumIncompleteLength: 1, maximumLength: maximum) { data, _, complete, error in
            if let error { box.resume(.failure(error)); return }
            box.resume(.success(ReceivedChunk(data: data, complete: complete)))
        }
        let chunk = try await box.value()
        return (chunk.data, chunk.complete)
    }
}

struct ReceivedChunk: Sendable {
    var data: Data?
    var complete: Bool
}

/// A continuation that can only be resumed once, whichever callback fires.
final class OneShot<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, any Error>?
    private var continuation: CheckedContinuation<T, any Error>?

    func resume(_ r: Result<T, any Error>) {
        let c: CheckedContinuation<T, any Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = r
            defer { continuation = nil }
            return continuation
        }
        c?.resume(with: r)
    }

    func value() async throws -> T {
        try await withCheckedThrowingContinuation { c in
            let ready: Result<T, any Error>? = lock.withLock {
                if let result { return result }
                continuation = c
                return nil
            }
            if let ready { c.resume(with: ready) }
        }
    }
}
