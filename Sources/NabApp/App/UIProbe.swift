import Foundation

/// Debug builds only: with `NAB_UI_PROBE=<file>` the app appends one line per UI state change (`ask presence=…`,
/// `route=…`, `toast=…`, …), so a scripted run can prove what happened without screen or accessibility access.
/// Each line starts with the seconds since launch. Release builds compile every call away.
@MainActor
enum UIProbe {
    /// Writes `line`.
    static func log(_ line: @autoclosure () -> String) {
        #if DEBUG
            guard let handle else { return }
            let stamp = String(format: "%.3f", Date.now.timeIntervalSince(start))
            handle.write(Data("\(stamp) \(line())\n".utf8))
        #endif
    }

    /// Writes `key=value …` only when it differs from the last line written for `key`, for state that observation
    /// re-reads more often than it changes.
    static func state(_ key: String, _ value: @autoclosure () -> String) {
        #if DEBUG
            guard handle != nil else { return }
            let value = value()
            guard last[key] != value else { return }
            last[key] = value
            log("\(key)\(value)")
        #endif
    }

    /// Debug builds only: `NAB_NO_OUTSIDE_CLICKS=1` leaves out the monitors that close a floating window on a click
    /// in another app, so a scripted run is not closed by whatever the person at the Mac is clicking; the run sends
    /// `ask:outside` instead.
    static let ignoresOutsideClicks: Bool = {
        #if DEBUG
            ProcessInfo.processInfo.environment["NAB_NO_OUTSIDE_CLICKS"] == "1"
        #else
            false
        #endif
    }()

    #if DEBUG
        private static let start = Date.now
        private static var last: [String: String] = [:]
        private static let handle: FileHandle? = {
            guard let path = ProcessInfo.processInfo.environment["NAB_UI_PROBE"], !path.isEmpty else { return nil }
            FileManager.default.createFile(atPath: path, contents: nil)
            let handle = FileHandle(forWritingAtPath: path)
            handle?.seekToEndOfFile()
            return handle
        }()
    #endif
}
