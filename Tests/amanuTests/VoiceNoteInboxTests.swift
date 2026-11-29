import AVFoundation
import Foundation
import Testing

@testable import amanu

/// The inbox's decisions — what is ready, what is still arriving, where a
/// finished file goes — without a watcher, a timer or iCloud.
struct VoiceNoteInboxTests {
    private static func folder(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("amanu-inbox-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private static func file(_ dir: URL, _ name: String, age: TimeInterval, now: Date) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    @Test("Only settled audio at the top level is ready; fresh files ask for a later look")
    func candidates() throws {
        let dir = try Self.folder("candidates")
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let old = VoiceNoteInbox.settleTime * 3
        try Self.file(dir, "thought.m4a", age: old, now: now)
        try Self.file(dir, "clip.mov", age: old, now: now)
        try Self.file(dir, "notes.txt", age: old, now: now)
        try Self.file(dir, "arriving.m4a", age: 1, now: now)
        try Self.file(dir, ".DS_Store", age: old, now: now)
        let placeholder = try Self.file(dir, ".later.m4a.icloud", age: old, now: now)
        let archived = dir.appendingPathComponent(VoiceNoteInbox.importedFolder)
        try FileManager.default.createDirectory(at: archived, withIntermediateDirectories: true)
        try Self.file(archived, "done.m4a", age: old, now: now)

        let found = VoiceNoteInbox.candidates(in: dir, now: now)

        #expect(found.ready.map(\.lastPathComponent) == ["clip.mov", "thought.m4a"])
        #expect(found.placeholders.map(\.lastPathComponent) == [placeholder.lastPathComponent])
        #expect(found.settling)
    }

    @Test("Nothing arriving means no later look is owed")
    func nothingSettling() throws {
        let dir = try Self.folder("quiet")
        defer { try? FileManager.default.removeItem(at: dir) }
        try Self.file(dir, "a.m4a", age: VoiceNoteInbox.settleTime * 3, now: Date())
        #expect(!VoiceNoteInbox.candidates(in: dir, now: Date()).settling)
    }

    @Test("Inside means directly inside, not in an archive folder below")
    func inside() throws {
        let dir = try Self.folder("inside")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(VoiceNoteInbox.isInside(dir.appendingPathComponent("a.m4a"), dir))
        #expect(!VoiceNoteInbox.isInside(
            dir.appendingPathComponent("Imported/a.m4a"), dir))
        #expect(!VoiceNoteInbox.isInside(
            FileManager.default.temporaryDirectory.appendingPathComponent("a.m4a"), dir))
    }

    @Test("Archiving never overwrites a memo with the same name")
    func archiveKeepsBoth() throws {
        let dir = try Self.folder("archive")
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("Imported")
        let first = try Self.file(dir, "memo.m4a", age: 0, now: Date())
        #expect(VoiceNoteInbox.archive(first, into: target)?.lastPathComponent == "memo.m4a")
        let second = try Self.file(dir, "memo.m4a", age: 0, now: Date())
        #expect(VoiceNoteInbox.archive(second, into: target)?.lastPathComponent == "memo 2.m4a")
        #expect(!FileManager.default.fileExists(atPath: second.path))
    }

    @Test("A note gets the note template and prompt; a meeting keeps the meeting ones")
    func promptsByKind() {
        var settings = Config.SummarySettings()
        settings.template = "MEETING TEMPLATE"
        settings.noteTemplate = "NOTE TEMPLATE"

        let note = Summarizer.prompts(isNote: true, settings: settings)
        let meeting = Summarizer.prompts(isNote: false, settings: settings)

        #expect(note.template == "NOTE TEMPLATE")
        #expect(meeting.template == "MEETING TEMPLATE")
        #expect(note.system.contains("voice note"))
        #expect(!note.system.contains("\"them\""))
        #expect(meeting.system.contains("meeting"))
    }

    @Test("The built-in note template is what an untouched config reads")
    func defaultNoteTemplate() {
        #expect(Config.summary(in: [:]).noteTemplate == SummaryTemplate.note)
        #expect(Config.summary(in: ["summary": ["note_template": "mine"]]).noteTemplate == "mine")
    }

    /// The whole path a memo takes, minus the app's three lines of wiring:
    /// the real watcher sees a file arrive, the real importer turns it into a
    /// note session, and the file ends up in Imported/.
    @MainActor
    @Test("A memo moved into the inbox becomes a note session and is archived")
    func endToEnd() async throws {
        let base = try Self.folder("e2e")
        defer { try? FileManager.default.removeItem(at: base) }
        let inboxDir = base.appendingPathComponent("Inbox", isDirectory: true)
        let recordings = base.appendingPathComponent("Recordings", isDirectory: true)

        var delivered: [URL] = []
        let inbox = VoiceNoteInbox(setting: { inboxDir }) { delivered += $0 }
        inbox.start()
        defer { inbox.stop() }
        #expect(FileManager.default.fileExists(
            atPath: inboxDir.appendingPathComponent(VoiceNoteInbox.importedFolder).path))

        // Written elsewhere and moved in, as a sync client does: a rename
        // keeps the old modification date, so it is settled on arrival.
        let outside = base.appendingPathComponent("shower thought.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000))
        buffer.frameLength = 8_000
        for i in 0..<8_000 { buffer.floatChannelData![0][i] = sin(Float(i) * 0.05) * 0.3 }
        try AVAudioFile(forWriting: outside, settings: format.settings).write(from: buffer)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: outside.path)
        let memo = inboxDir.appendingPathComponent("shower thought.wav")
        try FileManager.default.moveItem(at: outside, to: memo)

        for _ in 0..<50 where delivered.isEmpty {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(delivered.map(\.lastPathComponent) == ["shower thought.wav"])

        let coordinator = MediaImportCoordinator(
            root: recordings, isNote: { VoiceNoteInbox.isInside($0, inboxDir) })
        let result = await coordinator.importFiles(delivered)
        inbox.settle(result)

        let session = try #require(result.imported.first?.session)
        #expect(SessionKind.isNote(session))
        #expect(FileManager.default.fileExists(
            atPath: session.appendingPathComponent("source.m4a").path))
        #expect(!FileManager.default.fileExists(atPath: memo.path))
        #expect(FileManager.default.fileExists(atPath: inboxDir
            .appendingPathComponent(VoiceNoteInbox.importedFolder)
            .appendingPathComponent("shower thought.wav").path))

        // Settled files are not offered again.
        delivered = []
        inbox.scan()
        #expect(delivered.isEmpty)
    }
}
