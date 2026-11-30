import AVFoundation
import Foundation
import Testing

@testable import amanu

/// Reading pocket-libre's folder in place: which files are ready, what is
/// remembered, and how a recording is dated.
struct PocketFolderTests {
    private static func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("amanu-pocket-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private static func file(_ dir: URL, _ name: String, bytes: Int = 10, age: TimeInterval = 3_600) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(repeating: 1, count: bytes).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private static func downloads(_ dir: URL, _ entries: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: entries)
            .write(to: dir.appendingPathComponent(".downloads.json"))
    }

    @Test("pocket-libre's verified downloads are ready; unverified or short ones wait")
    func verified() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("2026-12-03")
        try Self.file(day, "20261203091500.mp3", bytes: 10)
        try Self.file(day, "20261203101500.mp3", bytes: 10)
        try Self.file(day, "20261203111500.mp3", bytes: 4)
        try Self.file(day, "20261203121500.mp3.part", bytes: 4)
        try Self.downloads(day, [
            "20261203091500.mp3": ["size": 10, "duration_s": 60],
            "20261203101500.mp3": ["verified": false],
            "20261203111500.mp3": ["size": 10, "duration_s": 60],
        ])
        let found = PocketFolder.candidates(in: root, ledger: [:], now: Date())
        #expect(found.ready.map(\.lastPathComponent) == ["20261203091500.mp3"])
        #expect(found.settling)
    }

    @Test("A file copied in by hand is taken once it has settled")
    func unrecorded() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.file(root, "old.m4a", age: 3_600)
        try Self.file(root, "new.m4a", age: 1)
        try Self.file(root, "notes.txt", age: 3_600)
        let found = PocketFolder.candidates(in: root, ledger: [:], now: Date())
        #expect(found.ready.map(\.lastPathComponent) == ["old.m4a"])
        #expect(found.settling)
    }

    @Test("The ledger keeps a file from coming back, unless it changed size")
    func ledger() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try Self.file(root, "a.mp3", bytes: 10)
        let path = file.standardizedFileURL.path
        #expect(PocketFolder.candidates(
            in: root, ledger: [path: .init(size: 10)], now: Date()).ready.isEmpty)
        #expect(PocketFolder.candidates(
            in: root, ledger: [path: .init(size: 5)], now: Date()).ready.count == 1)

        let store = root.appendingPathComponent("ledger.json")
        PocketFolder.writeLedger([path: .init(size: 10, failed: "bad")], to: store)
        #expect(PocketFolder.readLedger(store)[path] == .init(size: 10, failed: "bad"))
    }

    @Test("A recording is dated by its file name, in local time")
    func dating() throws {
        let date = try #require(PocketFolder.recordedAt(URL(fileURLWithPath: "/x/20261203091530.mp3")))
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        #expect([parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second]
            == [2026, 12, 3, 9, 15, 30])
        #expect(PocketFolder.recordedAt(URL(fileURLWithPath: "/x/memo.mp3")) == nil)
        #expect(PocketFolder.isInside(URL(fileURLWithPath: "/a/b/2026/x.mp3"), URL(fileURLWithPath: "/a/b")))
        #expect(!PocketFolder.isInside(URL(fileURLWithPath: "/a/bc/x.mp3"), URL(fileURLWithPath: "/a/b")))
    }

    /// The watcher finds a verified download, the importer dates it from
    /// its name, the file stays put, and it is not offered again.
    @MainActor
    @Test("A Pocket file becomes a dated session and stays where it was")
    func endToEnd() async throws {
        let base = try Self.folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let pocketDir = base.appendingPathComponent("Pocket Libre", isDirectory: true)
        let day = pocketDir.appendingPathComponent("2026-12-03", isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let recordings = base.appendingPathComponent("Recordings", isDirectory: true)
        let ledgerFile = base.appendingPathComponent("ledger.json")

        let audio = day.appendingPathComponent("20261203091530.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000))
        buffer.frameLength = 8_000
        for i in 0..<8_000 { buffer.floatChannelData![0][i] = sin(Float(i) * 0.05) * 0.3 }
        try AVAudioFile(forWriting: audio, settings: format.settings).write(from: buffer)
        let size = try #require(try audio.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        try Self.downloads(day, ["20261203091530.wav": ["size": size, "duration_s": 1]])

        var delivered: [URL] = []
        let pocket = PocketFolder(setting: { pocketDir }, ledger: ledgerFile) { delivered += $0 }
        pocket.start()
        defer { pocket.stop() }
        #expect(delivered.map(\.lastPathComponent) == ["20261203091530.wav"])

        let coordinator = MediaImportCoordinator(
            root: recordings, isNote: { _ in false },
            recordedAt: { PocketFolder.isInside($0, pocketDir) ? PocketFolder.recordedAt($0) : nil })
        let result = await coordinator.importFiles(delivered)
        pocket.settle(result)

        let session = try #require(result.imported.first?.session)
        let meta = try #require(SessionState.read(session))
        #expect(meta["title"] as? String == "Pocket recording")
        let started = try #require((meta["started"] as? String).flatMap(ISO8601DateFormatter().date(from:)))
        #expect(started == PocketFolder.recordedAt(audio))
        #expect(session.lastPathComponent.hasPrefix("2026.12.03-0915"))
        #expect(FileManager.default.fileExists(atPath: audio.path))

        delivered = []
        pocket.scan()
        #expect(delivered.isEmpty)
    }
}
