import Foundation

/// A question put to every recording at once: the best-matching passages are
/// found locally, and only those go to the model that answers.
///
/// Where they go is the summary's route. Asking shows a model transcripts
/// just as summarizing does, so it may go exactly where a summary may and
/// nowhere a summary may not; with summaries off, there is nothing to ask.
enum Ask {
    struct Answer: Sendable {
        let text: String
        /// The excerpts the model was shown, numbered as it cites them: [1]
        /// is `sources[0]`.
        let sources: [AskIndex.Passage]
        let backend: String
    }

    enum Failure: Error, CustomStringConvertible {
        case noQuestion
        case noBackend
        case nothingFound
        case allFailed([String])

        var description: String {
            switch self {
            case .noQuestion: return "Ask a question."
            case .noBackend:
                return "No model may read recordings: summaries are off, or no summary backend is set up."
            case .nothingFound: return "No recording mentions anything in that question."
            case .allFailed(let errors): return "No backend answered: " + errors.joined(separator: "; ")
            }
        }
    }

    /// How much transcript the model is shown. Inside every backend's limit
    /// with room for the instructions and the answer.
    static let budget = 40_000

    static func answer(
        _ question: String,
        root: URL,
        backends: [LLMBackend]? = nil
    ) async throws -> Answer {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { throw Failure.noQuestion }
        let backends = backends ?? MeetingEgress.backends(for: .summary)
        guard !backends.isEmpty else { throw Failure.noBackend }

        let all = AskIndex.passages(root: root)
        var errors: [String] = []
        for backend in backends {
            let limit = min(budget, (backend.promptLimit ?? budget) - question.count - 2_000)
            let sources = AskIndex.rank(all, for: question, budget: max(limit, 2_000))
            guard !sources.isEmpty else { throw Failure.nothingFound }
            do {
                let text = try await backend.call(system, prompt(question: question, sources: sources))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw LLMError.emptyResponse(backend.name) }
                return Answer(text: text, sources: sources, backend: backend.name)
            } catch {
                errors.append("\(backend.name): \(error)")
            }
        }
        throw Failure.allFailed(errors)
    }

    static let system = """
    You answer questions about a person's own recorded research meetings and voice notes, \
    using only the numbered excerpts you are given.
    Cite every claim with the excerpt number in square brackets, like [2]. \
    If the excerpts do not answer the question, say so plainly and do not guess.
    Answer in the language of the question. Be brief. \
    The transcripts are machine-made and contain recognition errors; read past odd words.
    """

    static func prompt(question: String, sources: [AskIndex.Passage]) -> String {
        let excerpts = sources.enumerated().map { index, passage in
            "[\(index + 1)] \(passage.label)\n\(passage.text)"
        }
        return "Question: \(question)\n\nExcerpts:\n\n"
            + excerpts.joined(separator: "\n\n---\n\n")
    }

    /// The answer with its sources listed under it, as Markdown.
    static func markdown(_ answer: Answer) -> String {
        let cited = Set(citations(in: answer.text))
        let lines = answer.sources.enumerated()
            .filter { cited.contains($0.offset + 1) }
            .map { "\($0.offset + 1). [\(escaped($0.element.label))](\(link(for: $0.element)))" }
        guard !lines.isEmpty else { return answer.text }
        return answer.text + "\n\n**Sources**\n\n" + lines.joined(separator: "\n")
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
    }

    /// The citation numbers that appear in `text`, in order of appearance.
    static func citations(in text: String) -> [Int] {
        var found: [Int] = []
        let scanner = text as NSString
        let regex = try! NSRegularExpression(pattern: #"\[(\d+(?:\s*,\s*\d+)*)\]"#)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: scanner.length)) {
            for part in scanner.substring(with: match.range(at: 1)).split(separator: ",") {
                if let n = Int(part.trimmingCharacters(in: .whitespaces)), !found.contains(n) {
                    found.append(n)
                }
            }
        }
        return found
    }

    /// The file a source opens to: the summary for a summary, the
    /// transcript for a passage of one.
    static func link(for passage: AskIndex.Passage) -> String {
        let file = passage.isSummary ? "summary.md" : "transcript.md"
        return passage.session.appendingPathComponent(file).absoluteString
    }
}
