import Foundation

/// Claude Code keeps `<claude home>/sessions/<pid>.json` while an interactive process runs
/// (`{"pid":…, "sessionId":…, "cwd":…, …}`; seen on CLI 2.1.334–2.1.335, undocumented). C2D reads it for the
/// foreground process of its own terminals, so a `claude` typed by hand in a C2D shell can be attributed by the
/// id Claude itself chose. Missing, malformed, or mismatched files give nil: never a guess.
public enum ClaudeSessionFile {
    public struct Entry: Equatable, Sendable {
        public let sessionID: String
        public let cwd: String
    }

    public static func read(pid: Int32, claudeHome: URL = ClaudeTranscriptReader.defaultClaudeHome()) -> Entry? {
        let url = claudeHome.appendingPathComponent("sessions").appendingPathComponent("\(pid).json")
        guard let data = try? Data(contentsOf: url), data.count < 64 * 1024,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (obj["pid"] as? NSNumber)?.int32Value == pid,
              let id = SessionAttributor.normalized(obj["sessionId"] as? String),
              let cwd = obj["cwd"] as? String, cwd.hasPrefix("/") else { return nil }
        return Entry(sessionID: id, cwd: cwd)
    }
}
