import Foundation

/// Recordings from a Pocket recorder, read where pocket-libre leaves them.
///
/// pocket-libre (github.com/shahcolate/pocket-libre) pulls a Pocket's MP3s
/// over Bluetooth or the device's Wi-Fi into `<folder>/<date>/<timestamp>.mp3`,
/// and downloads again any file that is no longer there. So unlike the
/// voice-note inbox, this folder is never changed: each file is imported in
/// place and remembered in a ledger of Amanu's own, by path and size.
///
/// A file is taken once pocket-libre's `.downloads.json` beside it records it
/// as a verified download. That record is written only after the size the
/// device announced was checked, so a transfer cut off half-way is never
/// imported. A file with no record at all — copied in by hand — is taken once
/// it has sat untouched for `settleTime`.
@MainActor
final class PocketFolder {
    nonisolated static let settleTime: TimeInterval = 30
    nonisolated static let ledgerName = "pocket-imported.json"
    private static let pollInterval: TimeInterval = 60

    private let deliver: ([URL]) -> Void
    private let setting: () -> URL?
    private let ledgerFile: URL
    private var folder: URL?
    private var watcher: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var pendingScan: DispatchWorkItem?
    private var handedOver: Set<String> = []

    init(setting: @escaping () -> URL? = { Config.importPocketFolder() },
         ledger: URL = Home.current.configFile.deletingLastPathComponent()
            .appendingPathComponent(PocketFolder.ledgerName),
         deliver: @escaping ([URL]) -> Void) {
        self.setting = setting
        self.ledgerFile = ledger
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

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        stopWatching()
        folder = nil
    }

    private func reconfigure() {
        let wanted = setting()?.standardizedFileURL
        guard wanted?.path != folder?.path else { return }
        stopWatching()
        folder = wanted
        guard let wanted else { return }
        try? FileManager.default.createDirectory(at: wanted, withIntermediateDirectories: true)

        // The top level changes when a new day's folder appears; files added
        // to an existing day are found by the poll.
        let fd = open(wanted.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.scheduleScan(after: 2) }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watcher = source
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        FileHandle.standardError.write(Data("pocket folder → \(wanted.path)\n".utf8))
        scan()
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
        let found = Self.candidates(in: folder, ledger: Self.readLedger(ledgerFile), now: Date())
        let fresh = found.ready.filter { !handedOver.contains($0.path) }
        if !fresh.isEmpty {
            handedOver.formUnion(fresh.map(\.path))
            deliver(fresh)
        }
        if found.settling { scheduleScan(after: Self.settleTime) }
    }

    /// Remember what the importer finished with. A failure is remembered
    /// too, or it would be retried every minute; deleting its line from the
    /// ledger offers it again. A cancelled file is not remembered.
    func settle(_ result: MediaImportCoordinator.Result) {
        guard let folder else { return }
        var ledger = Self.readLedger(ledgerFile)
        var changed = false
        func note(_ source: URL, failed: String? = nil) {
            guard Self.isInside(source, folder) else { return }
            handedOver.remove(source.path)
            ledger[source.path] = Entry(size: Self.size(of: source) ?? 0, failed: failed)
            changed = true
        }
        result.imported.forEach { note($0.source) }
        result.duplicates.forEach { note($0.source) }
        result.failures.forEach { note($0.source, failed: $0.message) }
        if changed { Self.writeLedger(ledger, to: ledgerFile) }
    }

    // MARK: - pure parts

    struct Entry: Codable, Equatable {
        var size: Int64
        var failed: String?
    }

    struct Candidates: Equatable {
        var ready: [URL] = []
        var settling = false
    }

    nonisolated static let audioExtensions: Set<String> = ["mp3", "m4a", "wav"]

    /// The audio under `folder` not yet imported at its current size, oldest
    /// recording first.
    nonisolated static func candidates(
        in folder: URL, ledger: [String: Entry], now: Date
    ) -> Candidates {
        var found = Candidates()
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let walker = fm.enumerator(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return found }

        var verified: [URL: [String: Any]] = [:]
        func record(for file: URL) -> [String: Any]? {
            let dir = file.deletingLastPathComponent()
            if verified[dir] == nil {
                let data = try? Data(contentsOf: dir.appendingPathComponent(".downloads.json"))
                verified[dir] = data.flatMap {
                    try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
                } ?? [:]
            }
            return verified[dir]?[file.lastPathComponent] as? [String: Any]
        }

        for case let file as URL in walker {
            guard audioExtensions.contains(file.pathExtension.lowercased()) else { continue }
            let values = try? file.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            let size = Int64(values?.fileSize ?? 0)
            let path = file.standardizedFileURL.path
            if let known = ledger[path], known.size == size { continue }

            if let entry = record(for: file) {
                // pocket-libre's own word: a verified download has its size.
                guard (entry["size"] as? NSNumber)?.int64Value == size else {
                    found.settling = true
                    continue
                }
            } else if let modified = values?.contentModificationDate,
                      now.timeIntervalSince(modified) < settleTime {
                found.settling = true
                continue
            }
            found.ready.append(file.standardizedFileURL)
        }
        found.ready.sort { $0.lastPathComponent < $1.lastPathComponent }
        return found
    }

    /// When a Pocket recording began, from pocket-libre's file name: the
    /// device's `YYYYMMDDHHmmss`, in this Mac's time zone, which is the one
    /// the device clock is set from.
    nonisolated static func recordedAt(_ url: URL) -> Date? {
        let stem = url.deletingPathExtension().lastPathComponent
        guard stem.count == 14, stem.allSatisfy(\.isNumber) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyyMMddHHmmss"
        return f.date(from: stem)
    }

    /// Whether `url` lies anywhere under the configured Pocket folder.
    nonisolated static func holds(_ url: URL) -> Bool {
        guard let folder = Config.importPocketFolder() else { return false }
        return isInside(url, folder)
    }

    nonisolated static func isInside(_ url: URL, _ folder: URL) -> Bool {
        let file = url.standardizedFileURL.resolvingSymlinksInPath().path
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        return file.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    nonisolated static func readLedger(_ file: URL) -> [String: Entry] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    nonisolated static func writeLedger(_ ledger: [String: Entry], to file: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(ledger) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    private nonisolated static func size(of url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init)
    }
}
