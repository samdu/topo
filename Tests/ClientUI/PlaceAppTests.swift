import XCTest

final class PlaceAppTests: XCTestCase {
    @MainActor private func run(off: Bool) throws {
        let path = ProcessInfo.processInfo.environment["PLACE_LOG"] ?? "/tmp/th-place-app.log"
        func mark(_ what: String) {
            let file = FileHandle(fileDescriptor: open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644), closeOnDealloc: true)
            file.write(Data("\(String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))) == \(off ? "main" : "fix") \(what)\n".utf8))
        }
        func wait(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        for up in [0, 0, 0, 1, 4] {
            XCUIDevice.shared.orientation = .portrait
            let app = ChatReading.launch(transcript: "place", tuning: "", softwareKeyboard: true,
                                         environment: ["PLACE_LOG": path, "PLACE_OFF": off ? "1" : "0"])
            defer { app.terminate() }
            wait(4)
            let window = app.windows.firstMatch
            mark("up \(up) launched \(window.frame.size)")
            XCUIDevice.shared.orientation = .landscapeLeft; wait(3)
            mark("landscape \(window.frame.size)")
            let divider = app.descendants(matching: .any)["things-divider"]
            mark("divider \(divider.exists ? "\(divider.frame)" : "none")")
            let x = divider.exists ? divider.frame.midX : window.frame.width
            func swipe() {
                let from = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x / 2, dy: window.frame.height * 0.3))
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: window.frame.height * 0.45)), withVelocity: .default, thenHoldForDuration: 0.2)
                wait(1)
            }
            for _ in 0..<up { swipe() }
            if divider.exists {
                for (dx, name) in [(-90.0, "narrower"), (180, "wider"), (-90, "back")] {
                    mark("drag \(name)")
                    let grip = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    grip.press(forDuration: 0.2, thenDragTo: grip.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: 60, thenHoldForDuration: 0.5)
                    wait(1.5)
                }
            }
            mark("turn to portrait"); XCUIDevice.shared.orientation = .portrait; wait(2.5)
            mark("turn to landscape"); XCUIDevice.shared.orientation = .landscapeLeft; wait(2.5)
            mark("keyboard up")
            let type = app.buttons["Type instead"]
            if type.exists { type.tap(); wait(2.5) }
            mark("keyboard \(app.keyboards.element.exists ? "is up" : "never came")")
            mark("turn with keyboard"); XCUIDevice.shared.orientation = .portrait; wait(2.5)
            mark("end \(up)")
        }
    }
    @MainActor func testKeyboardAtTheEnd() throws {
        let path = ProcessInfo.processInfo.environment["PLACE_LOG"] ?? "/tmp/th-place-app.log"
        func mark(_ what: String) {
            let file = FileHandle(fileDescriptor: open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644), closeOnDealloc: true)
            file.write(Data("\(String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))) == \(what)\n".utf8))
        }
        func wait(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        for round in 1...20 {
            XCUIDevice.shared.orientation = .landscapeLeft
            let app = ChatReading.launch(transcript: "place", tuning: "", softwareKeyboard: true, environment: ["PLACE_LOG": path, "PLACE_FORCE": round > 15 ? "1" : "0"])
            wait(3)
            mark("round \(round) keyboard up"); app.buttons["Type instead"].tap(); wait(2)
            mark("keyboard \(app.keyboards.element.exists ? "is up" : "never came")")
            mark("turn with it up"); XCUIDevice.shared.orientation = .portrait; wait(2.5)
            mark("turn back"); XCUIDevice.shared.orientation = .landscapeLeft; wait(2.5)
            mark("done"); app.terminate()
        }
    }
    @MainActor func testFix() throws { try run(off: false) }
    @MainActor func testMain() throws { try run(off: true) }
}
