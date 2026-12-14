import Foundation

/// A tagged event already in the calendar. `handle` is an opaque store id.
public struct ExistingEvent: Equatable {
    public var handle: String
    public var syncID: String
    public var fields: EventFields

    public init(handle: String, syncID: String, fields: EventFields) {
        self.handle = handle
        self.syncID = syncID
        self.fields = fields
    }
}

/// The calendar side, behind a protocol so the sync can be tested without EventKit.
public protocol EventStore {
    /// Identifier of the calendar with this title; throws if missing, ambiguous or read-only.
    func calendarID(named name: String) throws -> String
    /// Events in the calendar that carry a sync tag. Events without one are never returned.
    func taggedEvents(calendarID: String, in window: DateInterval) throws -> [ExistingEvent]
    func create(_ fields: EventFields, calendarID: String) throws
    func update(handle: String, to fields: EventFields) throws
    func remove(handle: String) throws
    func commit() throws
}

public struct Plan: Equatable {
    public var creates: [DesiredEvent] = []
    public var updates: [(handle: String, event: DesiredEvent)] = []
    public var removes: [ExistingEvent] = []

    public static func == (a: Plan, b: Plan) -> Bool {
        a.creates == b.creates && a.removes == b.removes
            && a.updates.map(\.handle) == b.updates.map(\.handle) && a.updates.map(\.event) == b.updates.map(\.event)
    }
}

/// Matches desired events to existing ones by note path. Unchanged events are left alone,
/// extra copies of an event are removed, and events with no note are removed.
public func makePlan(desired: [DesiredEvent], existing: [ExistingEvent]) -> Plan {
    var byID = Dictionary(grouping: existing, by: \.syncID)
    var plan = Plan()
    for event in desired {
        var matches = byID.removeValue(forKey: event.id) ?? []
        if matches.isEmpty {
            plan.creates.append(event)
            continue
        }
        // Keep an identical copy if there is one, so duplicates cost no update.
        let keep = matches.firstIndex { $0.fields == event.fields } ?? 0
        let kept = matches.remove(at: keep)
        if kept.fields != event.fields { plan.updates.append((kept.handle, event)) }
        plan.removes += matches
    }
    plan.removes += byID.keys.sorted().flatMap { byID[$0]! }
    return plan
}

/// One year back to three years ahead: EventKit queries cover at most four years.
public func syncWindow(now: Date = Date()) -> DateInterval {
    DateInterval(start: now.addingTimeInterval(-365 * 86400), end: now.addingTimeInterval(3 * 365 * 86400))
}

public struct SyncSummary {
    public var lines: [String] = []   // one "Calendar: created N, updated N, removed N" per calendar
    public var errors: [String] = []
}

/// Syncs every configured calendar. Errors in one calendar don't stop the others.
public func runSync(config: Config, store: EventStore, dryRun: Bool, verbose: Bool,
                    now: Date = Date(), log: (String) -> Void) -> SyncSummary {
    let window = syncWindow(now: now)
    var summary = SyncSummary()

    for calendarName in config.calendars {
        do {
            // A dry run can still show what would be created before the calendar exists.
            let calendarID: String?
            do {
                calendarID = try store.calendarID(named: calendarName)
            } catch where dryRun {
                log("warning: \(error) A real run would stop here.")
                calendarID = nil
            }
            var desired: [DesiredEvent] = []
            var seen = Set<String>()
            for source in config.sources where source.calendar == calendarName {
                for note in try scanNotes(vault: config.vaultURL, folder: source.folder) {
                    switch desiredEvent(path: note.path, props: note.props, order: note.order, source: source,
                                        config: config, window: window) {
                    case .event(let event):
                        if seen.insert(event.id).inserted { desired.append(event) }
                    case .skip(let reason):
                        if verbose { log("  skip \(note.path): \(reason)") }
                    case .invalid(let warning):
                        log("warning: \(warning)")
                    }
                }
            }

            let existing = try calendarID.map { try store.taggedEvents(calendarID: $0, in: window) } ?? []
            let plan = makePlan(desired: desired, existing: existing)
            if dryRun || verbose {
                for e in plan.creates { log("  + \(e.fields.title)  (\(describe(e.fields)))") }
                for u in plan.updates { log("  ~ \(u.event.fields.title)  (\(describe(u.event.fields)))") }
                for e in plan.removes { log("  - \(e.fields.title)  [\(e.syncID)]") }
            }
            if !dryRun, let calendarID {
                for e in plan.creates { try store.create(e.fields, calendarID: calendarID) }
                for u in plan.updates { try store.update(handle: u.handle, to: u.event.fields) }
                for e in plan.removes { try store.remove(handle: e.handle) }
                try store.commit()
            }
            summary.lines.append("\(calendarName): \(dryRun ? "would have " : "")created \(plan.creates.count), "
                + "updated \(plan.updates.count), removed \(plan.removes.count)")
        } catch {
            summary.errors.append("\(calendarName): \(error)")
        }
    }
    return summary
}

private func describe(_ f: EventFields) -> String {
    let fmt = DateFormatter()
    fmt.dateFormat = f.isAllDay ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
    let when = f.isAllDay ? fmt.string(from: f.start) : "\(fmt.string(from: f.start))–\(fmt.string(from: f.end).suffix(5))"
    let alerts = f.alarmOffsets.isEmpty ? "no alerts" : "\(f.alarmOffsets.count) alert(s)"
    return "\(when), \(alerts)"
}
