import Foundation
import UniformTypeIdentifiers

/// A folder that turns audio dropped into it into voice-note sessions.
///
/// The point is a phone: a Voice Memo saved to an iCloud Drive folder from
/// the share sheet arrives here without anyone opening the Mac. Everything
/// after the hand-over is the ordinary import pipeline; this type only decides
/// which files are ready, and afterwards moves each one out of the way so the
/// folder itself says what is still to do.
///
/// Readiness is judged by age rather than by any event: iCloud writes a file
/// in pieces and a half-downloaded memo looks like a whole one to a directory
/// listing. A file is handed over once it has gone untouched for
/// `settleTime`. Files iCloud has not downloaded at all appear as hidden
/// `.name.icloud` placeholders; those are asked for and picked up when they
/// land.
@MainActor
final class VoiceNoteInbox {
    nonisolated static let importedFolder = "Imported"
    nonisolated static let failedFolder = "Failed"
    nonisolated static let settleTime: TimeInterval = 10
    private static let pollInterval: TimeInterval = 60

    private let deliver: ([URL]) -> Void
    /// Where the inbox is, read again whenever the config changes. The
    /// setting in the program; a fixed folder in a test, which cannot point
    /// the person's real config anywhere.
    private let setting: () -> URL?
    private var folder: URL?
    private var watcher: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var pendingScan: DispatchWorkItem?
    /// Paths handed to the importer and not yet settled. Without this, every
    /// scan during a long conversion would queue the same file again.
    private var handedOver: Set<String> = []

    init(setting: @escaping () -> URL? = { Config.importInbox() },
         deliver: @escaping ([URL]) -> Void) {
        self.setting = setting
        self.deliver = deliver
    }

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: Config.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconfigure() }
        }
        reconfigure()
    }

    /// Follow the setting: a new path is watched from now on, an empty one
    /// stops watching. Files already handed over still settle wherever they
    /// came from.
    private func reconfigure() {
        let wanted = setting()?.standardizedFileURL
        guard wanted?.path != folder?.path else { return }
        stopWatching()
        folder = wanted
        guard let wanted else { return }

        let fm = FileManager.default
        for sub in [nil, Self.importedFolder, Self.failedFolder] {
            let dir = sub.map { wanted.appendingPathComponent($0, isDirectory: true) } ?? wanted
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let fd = open(wanted.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.scheduleScan(after: 1) }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watcher = source
        }
        // Directory events are not promised for changes iCloud makes on
        // another machine's behalf, so a slow poll backs the watcher up.
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        FileHandle.standardError.write(Data("voice-note inbox → \(wanted.path)\n".utf8))
        scan()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        stopWatching()
        folder = nil
    }

    private func stopWatching() {
        watcher?.cancel()
        watcher = nil
        timer?.invalidate()
        timer = nil
        pendingScan?.cancel()
        pendingScan = nil
    }

    private func scheduleScan(after delay: TimeInterval) {
        pendingScan?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.scan() }
        }
        pendingScan = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func scan() {
        guard let folder else { return }
        let found = Self.candidates(in: folder, now: Date())
        for placeholder in found.placeholders {
            try? FileManager.default.startDownloadingUbiquitousItem(at: placeholder)
        }
        let fresh = found.ready.filter { !handedOver.contains($0.path) }
        if !fresh.isEmpty {
            handedOver.formUnion(fresh.map(\.path))
            deliver(fresh)
        }
        if found.settling { scheduleScan(after: Self.settleTime) }
    }

    /// Move what the importer finished with out of the inbox. A duplicate is
    /// finished too: its audio is already a session. A failure goes to
    /// Failed/ rather than staying put, where every scan would retry it.
    /// A cancelled file stays where it is and is not offered again until the
    /// next launch — cancelling is somebody saying not now.
    func settle(_ result: MediaImportCoordinator.Result) {
        guard let folder else { return }
        let done = result.imported.map(\.source) + result.duplicates.map(\.source)
        for source in done where Self.isInside(source, folder) {
            Self.archive(source, into: folder.appendingPathComponent(Self.importedFolder))
            handedOver.remove(source.path)
        }
        for failure in result.failures where Self.isInside(failure.source, folder) {
            Self.archive(failure.source, into: folder.appendingPathComponent(Self.failedFolder))
            handedOver.remove(failure.source.path)
            FileHandle.standardError.write(Data(
                "voice note \(failure.source.lastPathComponent) failed: \(failure.message)\n".utf8))
        }
    }

    // MARK: - pure parts

    struct Candidates: Equatable {
        var ready: [URL] = []
        var placeholders: [URL] = []
        /// Whether some file was too new to take, so a later look is owed.
        var settling = false
    }

    /// The files in `folder` worth importing now. Only the top level: the
    /// archive folders live inside the inbox and must never be read back.
    nonisolated static func candidates(in folder: URL, now: Date) -> Candidates {
        var found = Candidates()
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [])
        else { return found }

        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = entry.lastPathComponent
            if name.hasPrefix(".") {
                if name.hasSuffix(".icloud") { found.placeholders.append(entry) }
                continue
            }
            let values = try? entry.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true,
                  let type = UTType(filenameExtension: entry.pathExtension),
                  type.conforms(to: .audiovisualContent)
            else { continue }
            if let modified = values?.contentModificationDate,
               now.timeIntervalSince(modified) < settleTime {
                found.settling = true
                continue
            }
            found.ready.append(entry)
        }
        return found
    }

    /// Whether `url` sits directly in the configured inbox — the importer's
    /// question when it decides a session is a voice note.
    nonisolated static func holds(_ url: URL) -> Bool {
        guard let inbox = Config.importInbox() else { return false }
        return isInside(url, inbox)
    }

    nonisolated static func isInside(_ url: URL, _ folder: URL) -> Bool {
        let parent = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        return parent.path == folder.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Move `url` into `dir`, never over a file already there: two memos
    /// can share a name, and the older one is still somebody's thought.
    @discardableResult
    nonisolated static func archive(_ url: URL, into dir: URL) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var destination = dir.appendingPathComponent(url.lastPathComponent)
        var n = 2
        while fm.fileExists(atPath: destination.path) {
            let name = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            destination = dir.appendingPathComponent(name)
            n += 1
        }
        do {
            try fm.moveItem(at: url, to: destination)
            return destination
        } catch {
            return nil
        }
    }
}
