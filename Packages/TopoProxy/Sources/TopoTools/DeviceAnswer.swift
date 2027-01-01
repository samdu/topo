/// What came of asking another device to run a call: its answer, or why there is none.
public enum DeviceAnswer: Equatable, Sendable {
    case answered(status: Int32, text: String)
    case unasked(String)
}
