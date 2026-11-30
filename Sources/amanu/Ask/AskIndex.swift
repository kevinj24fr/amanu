import Foundation

/// Every recording cut into passages a model can be shown, and a ranking of
/// them against a question.
///
/// There is no stored index. A recordings folder holds hundreds of sessions,
/// not millions, and reading their transcripts fresh takes well under a
/// second; an index on disk would be one more thing to go stale when a
/// transcript is redone or a speaker renamed. Ranking is BM25 over words —
/// no embeddings, so nothing is sent anywhere until the chosen passages go
/// to the model that answers.
enum AskIndex {
    struct Passage: Equatable, Sendable {
        let session: URL
        let title: String
        let started: Date?
        /// Where the passage begins in the recording; nil for a summary.
        let startMs: Int?
        let isSummary: Bool
        let text: String

        /// The excerpt's heading as the model sees it, and as a person reads
        /// it in the list of sources.
        var label: String {
            let date = started.map { Self.day.string(from: $0) } ?? session.lastPathComponent
            let place = isSummary ? "summary" : startMs.map { "at \(Self.clock($0))" } ?? ""
            return "\(title) — \(date)\(place.isEmpty ? "" : ", \(place)")"
        }

        static let day: DateFormatter = {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f
        }()

        static func clock(_ ms: Int) -> String {
            let s = ms / 1000
            return s >= 3600
                ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                : String(format: "%d:%02d", s / 60, s % 60)
        }
    }

    /// About a minute of talk: long enough to carry a thought whole, short
    /// enough that twenty of them fit any backend's prompt.
    static let passageChars = 1_200

    /// Every passage under `root`, oldest session first.
    static func passages(root: URL) -> [Passage] {
        SessionInventory.sessionFolders(in: root).flatMap(passages(in:))
    }

    static func passages(in dir: URL) -> [Passage] {
        let meta = SessionState.read(dir) ?? [:]
        let calendar = meta["calendar"] as? [String: Any]
        let title = (meta["title"] as? String) ?? (calendar?["title"] as? String)
            ?? (SessionKind.isNote(dir) ? "Voice note" : "Recording")
        let started = (meta["started"] as? String).flatMap(ISO8601DateFormatter().date(from:))

        var out: [Passage] = []
        if let summary = try? String(contentsOf: dir.appendingPathComponent("summary.md"), encoding: .utf8),
           !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append(Passage(session: dir, title: title, started: started, startMs: nil,
                               isSummary: true, text: summary))
        }
        guard let transcript = PostProcessor.readTranscript(dir) else { return out }
        let names = SpeakerNames.read(from: dir)

        var lines: [String] = []
        var size = 0
        var start: Int?
        func flush() {
            guard !lines.isEmpty else { return }
            out.append(Passage(session: dir, title: title, started: started, startMs: start,
                               isSummary: false, text: lines.joined(separator: "\n")))
            lines = []
            size = 0
            start = nil
        }
        for segment in transcript.segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let speaker = names?.name(for: segment.speaker) ?? segment.speaker
            let line = "\(speaker): \(text)"
            if size + line.count > passageChars { flush() }
            if start == nil { start = segment.start_ms }
            lines.append(line)
            size += line.count + 1
        }
        flush()
        return out
    }

    // MARK: - ranking

    /// The passages that best match `question`, best first, up to `budget`
    /// characters in all. A passage matching no word of the question is
    /// never returned: an empty answer is better than one built on noise.
    static func rank(_ passages: [Passage], for question: String, budget: Int) -> [Passage] {
        let query = Set(words(question)).subtracting(stopWords)
        guard !query.isEmpty, !passages.isEmpty else { return [] }

        let docs = passages.map(words)
        let avg = Double(docs.reduce(0) { $0 + $1.count }) / Double(docs.count)
        var df: [String: Int] = [:]
        for doc in docs {
            for term in Set(doc) where query.contains(term) { df[term, default: 0] += 1 }
        }
        let n = Double(docs.count)
        let k1 = 1.2, b = 0.75

        let scored: [(Int, Double)] = docs.enumerated().compactMap { index, doc in
            var tf: [String: Int] = [:]
            for term in doc where query.contains(term) { tf[term, default: 0] += 1 }
            guard !tf.isEmpty else { return nil }
            let length = Double(doc.count)
            let score = tf.reduce(0.0) { total, entry in
                let d = Double(df[entry.key] ?? 0)
                let idf = log(1 + (n - d + 0.5) / (d + 0.5))
                let f = Double(entry.value)
                return total + idf * f * (k1 + 1) / (f + k1 * (1 - b + b * length / max(avg, 1)))
            }
            return (index, score)
        }

        var chosen: [Passage] = []
        var used = 0
        for (index, _) in scored.sorted(by: { $0.1 > $1.1 || ($0.1 == $1.1 && $0.0 > $1.0) }) {
            let passage = passages[index]
            guard used + passage.text.count <= budget else { continue }
            chosen.append(passage)
            used += passage.text.count
        }
        return chosen
    }

    /// Lowercased words with diacritics folded, so "Müller" finds "muller"
    /// and "Experiment" finds "experiment".
    static func words(_ passage: Passage) -> [String] { words(passage.title + "\n" + passage.text) }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count > 1 }
    }

    /// The words that match everything and so rank nothing. English and
    /// German, the languages these recordings are in.
    static let stopWords: Set<String> = [
        "the", "and", "or", "of", "to", "in", "on", "at", "for", "is", "are", "was", "were",
        "be", "it", "this", "that", "with", "as", "by", "an", "what", "which", "who", "how",
        "did", "do", "does", "we", "you", "my", "me", "our", "about", "from", "have", "has",
        "had", "there", "when", "where", "why", "any", "all", "so", "if", "not", "no", "can",
        "der", "die", "das", "und", "oder", "ist", "sind", "war", "ein", "eine", "einen",
        "zu", "im", "mit", "von", "fur", "auf", "es", "ich", "wir", "sie", "was", "wie",
        "wer", "wo", "nicht", "den", "dem", "des", "auch", "uber", "haben", "hat",
    ]
}
