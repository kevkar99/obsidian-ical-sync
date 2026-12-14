// obsidian-ical-sync: mirror dated Obsidian notes into Apple Calendar.
import ICalSyncCore
import EventKit
import Foundation

let usage = """
    Usage: obsidian-ical-sync [--config <path>] [--dry-run] [--verbose] [--watch [--debounce <s>]]

      --config <path>  config file (default: \(Config.defaultPath))
      --dry-run        print planned changes without writing to the calendar
      --verbose        print per-note detail
      --watch          sync now, then again whenever notes in the source folders change
      --debounce <s>   with --watch: seconds to wait after the last change (default: 5)
    """

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

// MARK: - Arguments

var configPath = Config.defaultPath
var dryRun = false, verbose = false, watch = false
var debounce = 5.0
var args = CommandLine.arguments.dropFirst()
while let arg = args.popFirst() {
    switch arg {
    case "--config":
        guard let path = args.popFirst() else { fail(usage, code: 2) }
        configPath = path
    case "--dry-run": dryRun = true
    case "--verbose", "-v": verbose = true
    case "--watch": watch = true
    case "--debounce":
        guard let value = args.popFirst().flatMap(Double.init), value > 0, value.isFinite else {
            fail("--debounce needs a number of seconds greater than 0.\n\n\(usage)", code: 2)
        }
        debounce = value
    case "--help", "-h": print(usage); exit(0)
    default: fail("Unknown option '\(arg)'.\n\n\(usage)", code: 2)
    }
}
configPath = (configPath as NSString).expandingTildeInPath

// MARK: - EventKit

final class EventKitStore: EventStore {
    let store = EKEventStore()
    private var events: [String: EKEvent] = [:]  // handle -> event from the last fetch

    func requestAccess() -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return true
        case .notDetermined:
            let done = DispatchSemaphore(value: 0)
            var granted = false
            store.requestFullAccessToEvents { ok, _ in granted = ok; done.signal() }
            done.wait()
            return granted
        default: return false
        }
    }

    func calendarID(named name: String) throws -> String {
        let all = store.calendars(for: .event)
        let matches = all.filter { $0.title == name }
        guard let cal = matches.first else {
            let names = all.map(\.title).sorted().joined(separator: ", ")
            throw SyncError("Calendar '\(name)' not found. Create it in Calendar.app first. Existing calendars: \(names)")
        }
        guard matches.count == 1 else {
            let accounts = matches.map { $0.source.title }.joined(separator: ", ")
            throw SyncError("There are \(matches.count) calendars named '\(name)' (in \(accounts)). Rename one so the name is unique.")
        }
        guard cal.allowsContentModifications else { throw SyncError("Calendar '\(name)' is read-only.") }
        return cal.calendarIdentifier
    }

    func taggedEvents(calendarID: String, in window: DateInterval) throws -> [ExistingEvent] {
        guard let cal = store.calendar(withIdentifier: calendarID) else { throw SyncError("Calendar disappeared.") }
        events = [:]
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: [cal])
        return store.events(matching: predicate).compactMap { ev in
            guard let id = syncID(fromNotes: ev.notes) else { return nil }  // not ours: never touched
            let handle = UUID().uuidString
            events[handle] = ev
            return ExistingEvent(handle: handle, syncID: id, fields: EventFields(
                title: ev.title ?? "", notes: ev.notes ?? "", url: ev.url,
                start: ev.startDate, end: ev.endDate, isAllDay: ev.isAllDay,
                alarmOffsets: (ev.alarms ?? []).map(\.relativeOffset)))
        }
    }

    func create(_ fields: EventFields, calendarID: String) throws {
        let ev = EKEvent(eventStore: store)
        ev.calendar = store.calendar(withIdentifier: calendarID)
        try save(fields, to: ev)
    }

    func update(handle: String, to fields: EventFields) throws {
        guard let ev = events[handle] else { throw SyncError("Event not found.") }
        try save(fields, to: ev)
    }

    func remove(handle: String) throws {
        guard let ev = events[handle] else { throw SyncError("Event not found.") }
        try store.remove(ev, span: .thisEvent, commit: false)
    }

    func commit() throws { try store.commit() }

    private func save(_ f: EventFields, to ev: EKEvent) throws {
        ev.title = f.title
        ev.notes = f.notes
        ev.url = f.url
        ev.isAllDay = f.isAllDay
        ev.startDate = f.start
        ev.endDate = f.end
        ev.alarms = f.alarmOffsets.map { EKAlarm(relativeOffset: $0) }
        try store.save(ev, span: .thisEvent, commit: false)
    }
}

// MARK: - Run

let store = EventKitStore()
guard store.requestAccess() else {
    fail("No calendar access. Allow it in System Settings → Privacy & Security → Calendars.")
}

/// One full sync. Returns false if anything went wrong.
func syncOnce(log: @escaping (String) -> Void) -> Bool {
    let config: Config
    do { config = try Config.load(from: configPath) } catch { log("error: \(error)"); return false }
    store.store.refreshSourcesIfNecessary()
    let summary = runSync(config: config, store: store, dryRun: dryRun, verbose: verbose, log: log)
    summary.lines.forEach(log)
    summary.errors.forEach { log("error: \($0)") }
    return summary.errors.isEmpty
}

if watch {
    Watcher(configPath: configPath, debounce: debounce, sync: syncOnce).run()
} else {
    let ok = syncOnce { line in
        if line.hasPrefix("error:") || line.hasPrefix("warning:") {
            FileHandle.standardError.write(Data((line + "\n").utf8))
        } else {
            print(line)
        }
    }
    exit(ok ? 0 : 1)
}
