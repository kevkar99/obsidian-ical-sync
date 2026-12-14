import AppKit
import ICalSyncCore
import CoreServices
import Foundation

/// `--watch`: sync on start, then a full sync `debounce` seconds (default 5) after the last change
/// to a note in a source folder or to the config file, and after the Mac wakes. A sync only writes
/// events whose mapped fields changed, so edits to note bodies cause no calendar writes.
final class Watcher {
    private let configFile: String
    private let debounce: TimeInterval
    private let sync: (@escaping (String) -> Void) -> Bool
    private var stream: FSEventStreamRef?
    private var folders: [String] = []  // resolved source folders being watched
    private var pending: DispatchWorkItem?

    init(configPath: String, debounce: TimeInterval, sync: @escaping (@escaping (String) -> Void) -> Bool) {
        configFile = URL(fileURLWithPath: configPath).resolvingSymlinksInPath().path
        self.debounce = debounce
        self.sync = sync
    }

    func run() -> Never {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.log("woke from sleep")
            self?.schedule()
        }
        syncNow()
        while true { RunLoop.main.run() }
    }

    private func log(_ message: String) {
        let time = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])
        print("\(time) \(message)")
        fflush(stdout)
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.syncNow() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func syncNow() {
        _ = sync { [weak self] in self?.log($0) }
        // The config may have changed which folders to watch. If it's broken, keep the old ones.
        if let config = try? Config.load(from: configFile) {
            let new = config.sources.map {
                config.vaultURL.appendingPathComponent($0.folder).resolvingSymlinksInPath().path
            }
            if new != folders { folders = new; restartStream() }
        } else if stream == nil {
            restartStream()  // watch at least the config file, so fixing it triggers a sync
        }
    }

    private func restartStream() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        let paths = folders + [(configFile as NSString).deletingLastPathComponent]
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, _ in
            let watcher = Unmanaged<Watcher>.fromOpaque(info!).takeUnretainedValue()
            let paths = unsafeBitCast(rawPaths, to: NSArray.self) as? [String] ?? []
            if (0..<count).contains(where: { watcher.isRelevant(paths[$0], flags[$0]) }) {
                watcher.schedule()
            }
        }
        stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), min(1.0, debounce / 2),
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents
                                                              | kFSEventStreamCreateFlagUseCFTypes))
        guard let stream else { log("error: could not watch \(paths)"); return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        log("watching \(paths.joined(separator: ", "))")
    }

    /// Notes, folders (moves and deletes) and the config file; never hidden files like `.obsidian`.
    private func isRelevant(_ path: String, _ flags: FSEventStreamEventFlags) -> Bool {
        if path == configFile { return true }
        let dropped = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
        if flags & dropped != 0 { return true }
        guard let folder = folders.first(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return false }
        let relative = path.dropFirst(folder.count)
        if relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return false }
        let isDir = flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0
        return isDir || path.hasSuffix(".md")
    }
}
