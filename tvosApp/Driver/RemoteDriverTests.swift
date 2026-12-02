import XCTest

/// Development-only remote driver. Replays a script of Siri Remote presses
/// against the app and saves screenshots, so layout and focus can be checked
/// without a person holding the remote.
///
/// Inputs (pass with the TEST_RUNNER_ prefix to xcodebuild):
///   NUVIO_SCRIPT   space-separated steps:
///                  u d l r s(select) m(menu) p(play/pause) h(home)
///                  uN/dN/lN/rN (repeat N), wN (wait N seconds, decimals ok)
///                  shot:name (save screenshot), hold:s (long-press select)
///   NUVIO_ARGS     launch arguments for the app (space-separated)
///   NUVIO_SHOTS    directory for PNG screenshots (simulator: host path)
///   NUVIO_ATTACH   "0" to launch fresh, otherwise attach to the running app
final class RemoteDriverTests: XCTestCase {
    func testRunScript() throws {
        let env = ProcessInfo.processInfo.environment
        let script = env["NUVIO_SCRIPT"] ?? "w3 shot:home"
        let shots = env["NUVIO_SHOTS"].map(URL.init(fileURLWithPath:))
        let app = XCUIApplication()
        // A real Apple TV may be asleep: a remote press wakes it.
        if env["NUVIO_WAKE"] == "1" {
            XCUIRemote.shared.press(.menu)
            Thread.sleep(forTimeInterval: 4)
        }
        if env["NUVIO_ATTACH"] == "1" {
            app.activate()
        } else {
            app.launchArguments = (env["NUVIO_ARGS"] ?? "").split(separator: " ").map(String.init)
            app.launch()
        }
        let remote = XCUIRemote.shared
        for raw in script.split(separator: " ").map(String.init) {
            if raw.hasPrefix("shot:") {
                save(XCUIScreen.main.screenshot(), name: String(raw.dropFirst(5)), to: shots)
                continue
            }
            if raw.hasPrefix("type:") {
                // Text for the focused field; "_" stands for a space.
                app.typeText(String(raw.dropFirst(5)).replacingOccurrences(of: "_", with: " "))
                continue
            }
            if raw == "hold:s" {
                remote.press(.select, forDuration: 1.2)
                continue
            }
            let key = raw.prefix(1)
            let count = Double(raw.dropFirst()) ?? 1
            if key == "w" {
                Thread.sleep(forTimeInterval: count)
                continue
            }
            let button: XCUIRemote.Button
            switch key {
            case "u": button = .up
            case "d": button = .down
            case "l": button = .left
            case "r": button = .right
            case "s": button = .select
            case "m": button = .menu
            case "p": button = .playPause
            case "h": button = .home
            default: XCTFail("Unknown step \(raw)"); return
            }
            for _ in 0..<Int(count) {
                remote.press(button)
                Thread.sleep(forTimeInterval: 0.35)
            }
        }
    }

    private func save(_ screenshot: XCUIScreenshot, name: String, to directory: URL?) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
