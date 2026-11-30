import ArgumentParser
import Foundation

/// Every recording's words in one zip: one folder per session with its
/// summary, transcript and details, named so the archive reads in date order.
///
/// Audio stays out unless asked for. It is most of the size and none of what
/// an export is usually for — reading, searching, handing to another tool.
enum BulkExport {
    /// The files that carry a session's content. Logs, claims and state
    /// files are how this Mac works on a session, not part of it.
    static let textFiles = ["summary.md", "transcript.md", "transcript.json", "speakers.json",
                            "meta.json"]
    static let audioExtensions: Set<String> = ["m4a", "wav", "caf", "mp3", "aac", "flac"]

    struct Result: Sendable {
        let archive: URL
        let sessions: Int
    }

    enum Failure: Error, CustomStringConvertible {
        case nothingToExport(URL)
        case zip(String)

        var description: String {
            switch self {
            case .nothingToExport(let root): return "No recordings in \(root.path)."
            case .zip(let message): return "Couldn't write the zip: \(message)"
            }
        }
    }

    /// The default archive name, dated so a second export doesn't replace
    /// the first.
    static func defaultName(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return "Amanu export \(f.string(from: now)).zip"
    }

    /// Stage the chosen files and zip them to `archive`, replacing a file
    /// already there.
    static func export(root: URL, to archive: URL, audio: Bool) throws -> Result {
        let fm = FileManager.default
        let sessions = SessionInventory.sessionFolders(in: root)
        guard !sessions.isEmpty else { throw Failure.nothingToExport(root) }

        let stage = fm.temporaryDirectory.appendingPathComponent("amanu-export-\(UUID().uuidString)")
        let top = stage.appendingPathComponent(archive.deletingPathExtension().lastPathComponent)
        try fm.createDirectory(at: top, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }

        for dir in sessions {
            let target = top.appendingPathComponent(dir.lastPathComponent)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            for name in names where !name.hasPrefix(".") {
                let ext = (name as NSString).pathExtension.lowercased()
                guard textFiles.contains(name) || (audio && audioExtensions.contains(ext)) else {
                    continue
                }
                try fm.copyItem(at: dir.appendingPathComponent(name),
                                to: target.appendingPathComponent(name))
            }
        }

        try? fm.removeItem(at: archive)
        let output = try Subprocess.runSync(
            executable: "/usr/bin/ditto",
            arguments: ["-c", "-k", "--keepParent", top.path, archive.path],
            timeout: 600)
        guard output.status == 0 else {
            throw Failure.zip(String(decoding: output.stderr, as: UTF8.self))
        }
        return Result(archive: archive, sessions: sessions.count)
    }
}

/// `amanu export` — the same zip as the menu's Export all.
struct ExportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export",
        abstract: "Zip every recording's summary, transcript and details (audio with --audio)."
    )

    @Option(name: .long, help: "Recordings root directory (overrides the config file).")
    var out: String?

    @Option(name: .long, help: "Where to write the zip. Defaults to ~/Downloads.")
    var to: String?

    @Flag(name: .long, help: "Include the audio files.")
    var audio = false

    func run() throws {
        let root = Config.resolveRoot(cliOverride: out)
        let archive = to.map { URL(fileURLWithPath: $0.expandingTilde) }
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Downloads")
                .appendingPathComponent(BulkExport.defaultName())
        do {
            let result = try BulkExport.export(root: root, to: archive, audio: audio)
            print("\(result.sessions) session(s) → \(result.archive.path)")
        } catch {
            SessionLog.complain("\(error)")
            throw ExitCode(1)
        }
    }
}
