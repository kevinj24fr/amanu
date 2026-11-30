import Foundation
import Testing

@testable import amanu

/// Asking across recordings: what is found, what the model is shown, and how
/// the answer points back at the sessions — with a stand-in model.
struct AskTests {
    private static func root() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("amanu-ask-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private static func session(
        _ root: URL, _ name: String, title: String, lines: [String], summary: String? = nil
    ) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let meta: [String: Any] = ["title": title, "started": "2026-11-0\(name.suffix(1))T10:00:00Z"]
        try JSONSerialization.data(withJSONObject: meta).write(to: dir.appendingPathComponent("meta.json"))
        let transcript = Transcript(
            engine: "test", model: "test", created_at: "2026-11-01T10:00:00Z",
            segments: lines.enumerated().map {
                .init(speaker: $0.offset % 2 == 0 ? "me" : "them",
                      start_ms: $0.offset * 10_000, end_ms: $0.offset * 10_000 + 9_000, text: $0.element)
            })
        try JSONEncoder().encode(transcript).write(to: dir.appendingPathComponent("transcript.json"))
        try Data("transcript".utf8).write(to: dir.appendingPathComponent("transcript.md"))
        if let summary {
            try Data(summary.utf8).write(to: dir.appendingPathComponent("summary.md"))
        }
        try Data("log".utf8).write(to: dir.appendingPathComponent("transcribe.log"))
        try Data("audio".utf8).write(to: dir.appendingPathComponent("mic.m4a"))
        return dir
    }

    private static func fixture() throws -> URL {
        let root = try root()
        try session(root, "2026-11-01", title: "Lab meeting",
                    lines: ["The organoid batch failed again.", "We should switch to the new Matrigel lot."],
                    summary: "## Decisions\nSwitch Matrigel lot.")
        try session(root, "2026-11-02", title: "Shower thought",
                    lines: ["What if spatial transcriptomics could resolve the tumour margin?"])
        try session(root, "2026-11-03", title: "Grant call",
                    lines: ["Budget is due Friday.", "Reviewers asked about statistical power."])
        return root
    }

    @Test("Each session yields its summary and its transcript passages, with names and times")
    func passages() throws {
        let root = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let all = AskIndex.passages(root: root)
        #expect(all.count == 4)
        let summary = try #require(all.first { $0.isSummary })
        #expect(summary.title == "Lab meeting")
        #expect(summary.label.hasSuffix("summary"))
        let talk = try #require(all.first { !$0.isSummary && $0.title == "Lab meeting" })
        #expect(talk.text.contains("me: The organoid batch failed again."))
        #expect(talk.startMs == 0)
    }

    @Test("Long talk is cut into passages that start at the right time")
    func chunking() throws {
        let root = try Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let line = String(repeating: "word ", count: 100)
        try Self.session(root, "2026-11-01", title: "Long", lines: Array(repeating: line, count: 10))
        let all = AskIndex.passages(root: root)
        #expect(all.count > 1)
        #expect(all.allSatisfy { $0.text.count <= AskIndex.passageChars + line.count })
        #expect(all[1].startMs! > 0)
    }

    @Test("Ranking finds the passage that matches and ignores the rest")
    func ranking() throws {
        let root = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let all = AskIndex.passages(root: root)
        let hits = AskIndex.rank(all, for: "What did we decide about the Matrigel?", budget: 10_000)
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { $0.title == "Lab meeting" })
        #expect(AskIndex.rank(all, for: "what is the", budget: 10_000).isEmpty)
        #expect(AskIndex.rank(all, for: "TUMOUR", budget: 10_000).first?.title == "Shower thought")
    }

    @Test("Ranking stays inside the budget")
    func budget() throws {
        let root = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let all = AskIndex.passages(root: root)
        let hits = AskIndex.rank(all, for: "matrigel organoid budget power tumour", budget: 80)
        #expect(hits.reduce(0) { $0 + $1.text.count } <= 80)
    }

    @Test("Citations are read in order, without repeats, from single and grouped brackets")
    func citations() {
        #expect(Ask.citations(in: "A [2]. B [1, 3]. C [2].") == [2, 1, 3])
        #expect(Ask.citations(in: "nothing cited").isEmpty)
    }

    @Test("The model sees numbered excerpts; the answer lists only what it cited")
    func answer() async throws {
        let root = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let seen = Seen()
        let backend = LLMBackend(name: "stub", model: nil) { system, prompt in
            await seen.set(system, prompt)
            return "Switch to the new lot [1]."
        }
        let answer = try await Ask.answer("matrigel decision", root: root, backends: [backend])
        let (system, prompt) = await seen.get()
        #expect(system.contains("only the numbered excerpts"))
        #expect(prompt.hasPrefix("Question: matrigel decision"))
        #expect(prompt.contains("[1] Lab meeting"))
        #expect(!prompt.contains("Grant call"))
        #expect(answer.backend == "stub")

        let markdown = Ask.markdown(answer)
        #expect(markdown.contains("**Sources**"))
        #expect(markdown.contains("1. [Lab meeting"))
        #expect(!markdown.contains("2. ["))
    }

    @Test("A failing backend hands over to the next; no backends is its own error")
    func fallback() async throws {
        let root = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let broken = LLMBackend(name: "broken", model: nil) { _, _ in throw LLMError.http(500, "down") }
        let working = LLMBackend(name: "working", model: nil) { _, _ in "Friday [1]." }
        let answer = try await Ask.answer("budget due", root: root, backends: [broken, working])
        #expect(answer.backend == "working")

        await #expect(throws: Ask.Failure.self) {
            _ = try await Ask.answer("budget", root: root, backends: [])
        }
        await #expect(throws: Ask.Failure.self) {
            _ = try await Ask.answer("xylophone", root: root, backends: [working])
        }
    }

    @Test("Export zips each session's words, and its audio only when asked")
    func export() throws {
        let root = try Self.fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = root.deletingLastPathComponent().appendingPathComponent("export-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: zip) }

        func listing(audio: Bool) throws -> String {
            let result = try BulkExport.export(root: root, to: zip, audio: audio)
            #expect(result.sessions == 3)
            let out = try Subprocess.runSync(executable: "/usr/bin/unzip", arguments: ["-l", zip.path],
                                             timeout: 30)
            return String(decoding: out.stdout, as: UTF8.self)
        }
        let words = try listing(audio: false)
        #expect(words.contains("2026-11-01/summary.md"))
        #expect(words.contains("2026-11-03/transcript.json"))
        #expect(!words.contains("transcribe.log"))
        #expect(!words.contains("mic.m4a"))
        #expect(try listing(audio: true).contains("2026-11-02/mic.m4a"))
    }
}

private actor Seen {
    var value = ("", "")
    func set(_ a: String, _ b: String) { value = (a, b) }
    func get() -> (String, String) { value }
}
