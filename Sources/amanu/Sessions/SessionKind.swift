import Foundation

/// What a session is, as far as the summary is concerned. Recorded meetings
/// and ordinary imports carry no `kind` and are meetings; a file that came in
/// through the voice-note inbox is marked `note` in its meta.json, so the
/// mark survives a re-summary long after the inbox setting has changed.
enum SessionKind {
    static let note = "note"

    static func isNote(_ dir: URL) -> Bool {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return json["kind"] as? String == note
    }
}
