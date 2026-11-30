import Foundation

/// Turns a finished transcript into `summary.md`.
///
/// The backend chain lives in LLMBackend: subscription CLIs first, then API
/// keys, then ollama. Which of them may read the meeting is `MeetingEgress`'s
/// to say; summarizing is just one caller of it.
///
/// Nothing here is allowed to fail loudly. A missing summary is an
/// inconvenience; a transcript lost because summarizing threw is a lost
/// meeting. Every path logs and returns.
enum Summarizer {
    /// Above this, the transcript is summarized in pieces and the pieces are
    /// summarized together. Comfortably inside every backend's context window,
    /// including a small local model's.
    private static let maxCharsPerCall = 60_000

    /// Write summary.md for a finished session. Returns the backend that
    /// produced it, or nil if summarization is off or every backend failed.
    @discardableResult
    static func summarize(
        transcript: Transcript,
        context: [String],
        into dir: URL
    ) async -> String? {
        func log(_ message: String) { appendSessionLog(message, to: dir) }

        // Checked here and not only where the job began: naming can take
        // minutes, and the route below is read from the file as it is now.
        // Nothing is recorded, so the summary is still owed once the file
        // reads again.
        if let reason = Config.unreadableReason {
            log("summary waits — config.json can't be read (\(reason))")
            return nil
        }
        let settings = Config.summary()
        guard MeetingEgress.route(for: .summary) != nil else { return nil }

        let body = plainText(transcript)
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            log("summary skipped — the transcript is empty")
            return nil
        }

        let backends = MeetingEgress.backends(for: .summary)
        guard !backends.isEmpty else {
            log("summary skipped — no backend available")
            return nil
        }
        // Whether any backend failed in a way that passes. If one did, the
        // session is left marked for a later run rather than written off: a
        // meeting summarized on a plane should still get its summary that
        // evening, even if a backend that was reachable answered badly — the
        // one that wasn't may well answer. Only when every backend failed for
        // good, or the later runs have run out, is the summary given up on.
        var attempt = ChainAttempt()

        // Whatever we know about the meeting, above the transcript. Names in
        // particular: given a participant list, the summarizer writes "Anna
        // will send the contract" instead of "them will send the contract".
        let header = context.isEmpty ? "" : context.joined(separator: "\n") + "\n"
        for backend in backends {
            do {
                log("summarizing with \(backend.name)")
                let (system, template) = prompts(isNote: SessionKind.isNote(dir), settings: settings)
                let markdown = try await produce(
                    body: body, header: header, system: system, template: template,
                    backend: backend
                )
                let text = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw LLMError.emptyResponse(backend.name) }
                try Data((text + "\n").utf8).write(
                    to: dir.appendingPathComponent("summary.md"), options: .atomic
                )
                log("summary written by \(backend.name)")
                SessionState.update(dir, with: [
                    SessionState.Key.summaryStatus: nil,
                    SessionState.Key.summaryFailedFor: nil,
                    SessionState.Key.summaryDeferrals: nil,
                    SessionState.Key.summaryStale: nil,
                ])
                return backend.name
            } catch {
                // Falling through is the expected path when a subscription is
                // spent, so say which kind of failure this was — otherwise a
                // healthy hand-off reads like something broke.
                attempt.note(error, from: backend)
                log(LLMError.isUsageLimit(error)
                    ? "\(backend.name) is out of allowance — trying the next backend"
                    : "summary via \(backend.name) failed: \(error)")
            }
        }

        // Nothing answered. Record which kind of nothing, so a later pass can
        // tell "come back to this" from "this will never work".
        let previous = SessionState.value(dir, SessionState.Key.summaryDeferrals) as? Int ?? 0
        let verdict = attempt.verdict(after: previous)
        SessionState.update(dir, with: ChainAttempt.fields(
            for: verdict, previous: previous,
            statusKey: SessionState.Key.summaryStatus,
            fingerprintKey: SessionState.Key.summaryFailedFor,
            countKey: SessionState.Key.summaryDeferrals,
            fingerprint: MeetingEgress.fingerprint(for: .summary)))
        switch verdict {
        case .deferred:
            log("no backend answered, and at least one could not be reached — summary deferred, "
                + "will be retried later")
        case .gaveUp(let deferrals?):
            log("no backend has answered in \(deferrals) tries — giving up on the summary until "
                + "the summary settings, keys or backends change")
        case .gaveUp(nil):
            log("every backend failed for good — giving up on the summary until the "
                + "summary settings, keys or backends change")
        }
        return nil
    }

    // MARK: - prompting

    /// The instructions a session gets, by kind. A voice note is one person
    /// with no "them", so the meeting prompt's speaker labels and headings
    /// would only give the model something to invent against.
    static func prompts(isNote: Bool, settings: Config.SummarySettings)
        -> (system: String, template: String)
    {
        let (system, template) = isNote
            ? (noteSystemPrompt(language: settings.language), settings.noteTemplate)
            : (systemPrompt(language: settings.language), settings.template)
        return (system, settings.mindMap ? template + "\n\n" + mindMapInstructions : template)
    }

    static let mindMapInstructions = """
    Finish with a section "## Mind map" holding a Mermaid mind map of the main ideas \
    and how they connect: a ```mermaid code block starting with "mindmap", one root \
    node for the topic, at most three levels, short labels without brackets or quotes.
    """

    /// Write `summary.<style>.md` for a session that has a transcript, with
    /// the style's instructions in place of the template. The default
    /// summary and the session's state are left as they were.
    static func restyle(_ dir: URL, style: String) async throws -> (file: URL, backend: String) {
        guard let template = SummaryStyles.template(named: style) else {
            throw RestyleFailure.unknownStyle(style, SummaryStyles.names())
        }
        guard let transcript = PostProcessor.readTranscript(dir) else {
            throw RestyleFailure.noTranscript
        }
        let backends = MeetingEgress.backends(for: .summary)
        guard !backends.isEmpty else { throw RestyleFailure.noBackend }

        let names = SpeakerNames.read(from: dir)
        let body = transcript.segments
            .map { "\(names?.name(for: $0.speaker) ?? $0.speaker): \($0.text)" }
            .joined(separator: "\n")
        var settings = Config.summary()
        settings.template = template
        settings.noteTemplate = template
        let (system, full) = prompts(isNote: SessionKind.isNote(dir), settings: settings)
        var errors: [String] = []
        for backend in backends {
            do {
                let text = try await produce(
                    body: body, header: "", system: system, template: full, backend: backend)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw LLMError.emptyResponse(backend.name) }
                let file = SummaryStyles.file(for: style, in: dir)
                try Data((text + "\n").utf8).write(to: file, options: .atomic)
                appendSessionLog("\(style) summary written by \(backend.name)", to: dir)
                return (file, backend.name)
            } catch {
                errors.append("\(backend.name): \(error)")
            }
        }
        throw RestyleFailure.allFailed(errors)
    }

    enum RestyleFailure: Error, CustomStringConvertible {
        case unknownStyle(String, [String])
        case noTranscript
        case noBackend
        case allFailed([String])

        var description: String {
            switch self {
            case .unknownStyle(let name, let known):
                return "No style called \(name). Styles: \(known.joined(separator: ", "))."
            case .noTranscript: return "This recording has no transcript yet."
            case .noBackend: return "No model may read recordings: summaries are off, or no backend is set up."
            case .allFailed(let errors): return "No backend answered: " + errors.joined(separator: "; ")
            }
        }
    }

    private static func noteSystemPrompt(language: String?) -> String {
        let target = language.map { "Write the note in \($0)." }
            ?? "Write the note in the same language the voice note was spoken in."
        return """
        You are writing up a voice note from its transcript: one person thinking aloud.
        \(target) Translate the section headings into that language too.
        Invent nothing that isn't in the transcript, and keep the speaker's certainty as it was: \
        a guess stays a guess.
        The transcript is machine-made and contains recognition errors — read past odd \
        words rather than treating them as meaningful.
        """
    }

    private static func systemPrompt(language: String?) -> String {
        let target = language.map { "Write the note in \($0)." }
            ?? "Write the note in the same language the meeting was held in."
        return """
        You are taking notes on a meeting from its transcript.
        \(target) Translate the section headings into that language too.
        Invent nothing that isn't in the transcript. If something never came up, say so.
        The transcript is machine-made and contains recognition errors — read past odd \
        words rather than treating them as meaningful.
        Speakers are labelled "me" (the person recording) and "them" (everyone else).
        """
    }

    private static let chunkInstructions = """
    Below is one part of a long meeting transcript. Write a compact set of notes on it:
    what was discussed, what was decided, which tasks and questions came up.
    Facts from this part only, no preamble.
    """

    private static let mergeInstructions = """
    Below are consecutive notes on parts of a single meeting. Combine them into one note.
    """

    private static func produce(
        body: String,
        header: String,
        system: String,
        template: String,
        backend: LLMBackend
    ) async throws -> String {
        let limit = min(maxCharsPerCall, backend.promptLimit ?? maxCharsPerCall)
        if body.count <= limit {
            return try await backend.call(system, singlePassPrompt(
                body: body, header: header, template: template))
        }

        let chunks = split(body, limit: limit)
        var notes: [String] = []
        for (index, chunk) in chunks.enumerated() {
            notes.append(try await backend.call(
                system,
                "\(header)Part \(index + 1) of \(chunks.count).\n\(chunkInstructions)\n\n---\n\(chunk)"
            ))
        }
        return try await backend.call(
            system,
            "\(header)\n\(mergeInstructions)\n\(template)\n\n---\n"
                + notes.joined(separator: "\n\n---\n\n")
        )
    }

    /// The whole user-visible instruction for an ordinary meeting. Kept as a
    /// pure function so a custom template can be proven to replace, rather
    /// than accidentally sit beside, the built-in one.
    static func singlePassPrompt(body: String, header: String, template: String) -> String {
        "\(header)\n\(template)\n\n---\n\(body)"
    }

    /// The transcript as the summarizer sees it: one speaker-tagged line per
    /// segment, timestamps dropped — they cost tokens and add nothing to a
    /// summary.
    private static func plainText(_ transcript: Transcript) -> String {
        transcript.segments
            .map { "\($0.speaker): \($0.text)" }
            .joined(separator: "\n")
    }

    /// Split on line boundaries so a chunk never ends mid-sentence.
    private static func split(_ text: String, limit: Int) -> [String] {
        var chunks: [String] = []
        var current: [String] = []
        var size = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if size + line.count > limit && !current.isEmpty {
                chunks.append(current.joined(separator: "\n"))
                current = []
                size = 0
            }
            current.append(String(line))
            size += line.count + 1
        }
        if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }
        return chunks
    }

}
