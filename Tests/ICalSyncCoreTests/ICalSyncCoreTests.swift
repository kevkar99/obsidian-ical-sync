@testable import ICalSyncCore
import XCTest

final class FrontmatterTests: XCTestCase {
    func testParsesExampleNote() {
        let text = """
            ---
            deadline: 2026-12-20
            url: https://example.org/position
            tags:
              - job
            status: "Applied"
            title: 'Quoted: with colon'
            ---
            # Body
            status: ignored
            """
        XCTAssertEqual(parseFrontmatter(text), [
            "deadline": "2026-12-20", "url": "https://example.org/position",
            "tags": "job", "status": "Applied", "title": "Quoted: with colon",
        ])
    }

    func testNoFrontmatter() {
        XCTAssertEqual(parseFrontmatter("# Just a note\nstatus: x"), [:])
        XCTAssertEqual(parseFrontmatter("---\nstatus: x\n(no closing fence)"), [:])
    }

    func testLists() {
        let text = """
            ---
            tags:
              - job
              - "remote"
            - top-level item
            empty:
            inline: [a, 'b c', ]
            nested:
              key: ignored
            after: x
            ---
            """
        let pairs = parseFrontmatterPairs(text)
        XCTAssertEqual(pairs.map(\.key), ["tags", "empty", "inline", "nested", "after"])
        XCTAssertEqual(parseFrontmatter(text), [
            "tags": "job, remote, top-level item", "empty": "", "inline": "a, b c", "nested": "", "after": "x",
        ])
    }

    func testWindowsLineEndings() {
        XCTAssertEqual(parseFrontmatter("---\r\nstatus: Draft\r\n---\r\n"), ["status": "Draft"])
    }
}

final class DateTests: XCTestCase {
    let cal = Calendar(identifier: .gregorian)

    func testAllDay() throws {
        let due = try XCTUnwrap(parseDue("2026-12-20", calendar: cal))
        XCTAssertFalse(due.hasTime)
        XCTAssertEqual(cal.dateComponents([.year, .month, .day, .hour], from: due.date),
                       DateComponents(year: 2026, month: 12, day: 20, hour: 0))
    }

    func testTimed() throws {
        for s in ["2026-12-20T23:59", "2026-12-20 23:59", "2026-12-20T23:59:00"] {
            let due = try XCTUnwrap(parseDue(s, calendar: cal), s)
            XCTAssertTrue(due.hasTime)
            XCTAssertEqual(cal.dateComponents([.hour, .minute], from: due.date), DateComponents(hour: 23, minute: 59))
        }
    }

    func testRejectsInvalid() {
        for s in ["2026-02-30", "2026-13-01", "2026-12-20T25:00", "2026-12-20T12:60",
                  "20.12.2026", "2026-12-20 extra", "", "soon"] {
            XCTAssertNil(parseDue(s, calendar: cal), s)
        }
    }
}

final class TitleTests: XCTestCase {
    let icons = ["Applied": "📨"]

    func testEmojiWhenMapped() {
        XCTAssertEqual(renderTitle("{icon} {name}", name: "Acme", props: ["status": "Applied"], statusIcons: icons),
                       "📨 Acme")
    }

    func testBracketsWhenNotMapped() {
        XCTAssertEqual(renderTitle("{icon} {name}", name: "Acme", props: ["status": "Waiting"], statusIcons: icons),
                       "[Waiting] Acme")
    }

    func testEmptyPlaceholdersCollapse() {
        XCTAssertEqual(renderTitle("{icon} {name}", name: "Acme", props: [:], statusIcons: icons), "Acme")
        XCTAssertEqual(renderTitle("{name} · {status}", name: "Acme", props: [:], statusIcons: icons), "Acme")
        XCTAssertEqual(renderTitle("{status} - {name} · {city}", name: "Acme", props: [:], statusIcons: icons), "Acme")
        XCTAssertEqual(renderTitle("{name} · {missing} · {city}", name: "Acme", props: ["city": "Boston"],
                                   statusIcons: icons), "Acme · Boston")
    }
}

final class MappingTests: XCTestCase {
    let window = DateInterval(start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSinceNow: 10 * 365 * 86400))
    let source = Source(folder: "Applications", calendar: "Apps", dateKey: "deadline")
    let config = Config(vault: "/Vault Name", sources: [], statusIcons: ["Applied": "📨"],
                        hiddenStatuses: ["Rejected"], silentStatuses: ["Applied"], alertDaysBefore: [7, 1])

    func map(_ props: [String: String], source: Source? = nil) -> NoteResult {
        desiredEvent(path: "Applications/Job Interview.md", props: props, source: source ?? self.source,
                     config: config, window: window)
    }

    func testAllDayEvent() throws {
        guard case .event(let e) = map(["deadline": "2026-12-20", "status": "Draft", "url": "https://x.org"]) else {
            return XCTFail()
        }
        XCTAssertEqual(e.id, "Applications/Job Interview.md")
        XCTAssertEqual(e.fields.title, "[Draft] Job Interview")
        XCTAssertTrue(e.fields.isAllDay)
        XCTAssertEqual(e.fields.url, URL(string: "https://x.org"))
        XCTAssertEqual(e.fields.alarmOffsets, [-572_400, -54_000] as [TimeInterval])  // 09:00, 7 and 1 days before
        XCTAssertEqual(e.fields.notes, """
            status: Draft
            url: https://x.org

            Open note: obsidian://open?vault=Vault%20Name&file=Applications%2FJob%20Interview
            obsidian-sync: Applications/Job Interview.md
            """)
    }

    func testNotesListPropertiesWithValuesInNoteOrder() {
        let text = "---\nstatus: Draft\nurl: \ntags:\n  - job\ndeadline: 2026-12-20\ncity: Boston\n---\n"
        let pairs = parseFrontmatterPairs(text)
        XCTAssertEqual(pairs.map(\.key), ["status", "url", "tags", "deadline", "city"])
        guard case .event(let e) = desiredEvent(path: "A.md", props: parseFrontmatter(text), order: pairs.map(\.key),
                                                source: source, config: config, window: window) else { return XCTFail() }
        XCTAssertTrue(e.fields.notes.hasPrefix("status: Draft\ntags: job\ncity: Boston\n\nOpen note:"))
        XCTAssertNil(e.fields.url)
    }

    func testVaultNameFollowsSymlink() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let real = dir.appendingPathComponent("My Vault")
        let link = dir.appendingPathComponent("obsidian")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(Config(vault: link.path, sources: []).vaultName, "My Vault")
    }

    func testTimedEventIs30MinutesEndingAtDeadline() throws {
        guard case .event(let e) = map(["deadline": "2026-12-20T12:00"]) else { return XCTFail() }
        XCTAssertFalse(e.fields.isAllDay)
        XCTAssertEqual(e.fields.end.timeIntervalSince(e.fields.start), 1800)
        XCTAssertEqual(e.fields.alarmOffsets, [-603_000, -84_600] as [TimeInterval])  // relative to the deadline
    }

    func testSilentStatusHasNoAlerts() {
        guard case .event(let e) = map(["deadline": "2026-12-20", "status": "Applied"]) else { return XCTFail() }
        XCTAssertEqual(e.fields.title, "📨 Job Interview")
        XCTAssertEqual(e.fields.alarmOffsets, [])
    }

    func testSkips() {
        XCTAssertEqual(map([:]), .skip("no 'deadline'"))
        XCTAssertEqual(map(["deadline": "2026-12-20", "status": "Rejected"]), .skip("status 'Rejected' is hidden"))
        XCTAssertEqual(map(["deadline": "1960-01-01"]), .skip("date outside the sync window"))
        guard case .invalid(let msg) = map(["deadline": "2026-02-30"]) else { return XCTFail() }
        XCTAssertTrue(msg.contains("Applications/Job Interview.md"))
    }

    func testFilter() {
        var filtered = source
        filtered.filter = ["type": "job"]
        XCTAssertEqual(map(["deadline": "2026-12-20"], source: filtered), .skip("doesn't match filter"))
        guard case .event = map(["deadline": "2026-12-20", "type": "job"], source: filtered) else { return XCTFail() }
        XCTAssertTrue(matchesFilter(["a": "1", "b": "2"], ["a": "1"]))
        XCTAssertFalse(matchesFilter(["a": "1"], ["a": "1", "b": "2"]))
    }

    func testSyncTag() {
        XCTAssertEqual(obsidianLink(vault: "My Vault", path: "A/Bö c.md"),
                       "obsidian://open?vault=My%20Vault&file=A%2FB%C3%B6%20c")
        XCTAssertEqual(syncID(fromNotes: "status: x\n\nOpen note: …\nobsidian-sync: A/B c.md"), "A/B c.md")
        XCTAssertEqual(syncID(fromNotes: "obsidian-sync: A.md\nadded by hand"), "A.md")
        XCTAssertNil(syncID(fromNotes: "a manual event"))
        XCTAssertNil(syncID(fromNotes: nil))
    }
}

final class ConfigTests: XCTestCase {
    func testParsesExample() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../config.example.json")
        let config = try Config.parse(Data(contentsOf: url))
        XCTAssertFalse(config.sources.isEmpty)
        XCTAssertEqual(config.sources[0].titleTemplate, "{icon} {name}")
    }

    func testHelpfulErrors() {
        func error(_ json: String) -> String {
            do { _ = try Config.parse(Data(json.utf8)); return "" } catch { return "\(error)" }
        }
        XCTAssertTrue(error(#"{"sources": []}"#).contains("missing 'vault'"))
        XCTAssertTrue(error(#"{"vault": "relative", "sources": []}"#).contains("absolute"))
        XCTAssertTrue(error(#"{"vault": "~/v", "sources": []}"#).contains("empty"))
        XCTAssertTrue(error(#"{"vault": "~/v", "sources": [{"folder": "a", "calendar": "c"}]}"#)
            .contains("sources[0].dateKey"))
        XCTAssertTrue(error(#"{"vault": "~/v", "sources": [{"folder": "../x", "calendar": "c", "dateKey": "d"}]}"#)
            .contains("inside the vault"))
        XCTAssertTrue(error("{not json").contains("invalid JSON"))
    }
}

// MARK: - Diff

final class FakeStore: EventStore {
    var events: [String: (calendar: String, event: ExistingEvent)] = [:]
    var writes: [String] = []
    private var next = 0

    func calendarID(named name: String) throws -> String {
        guard name == "Apps" else { throw SyncError("Calendar '\(name)' not found") }
        return name
    }

    func taggedEvents(calendarID: String, in window: DateInterval) throws -> [ExistingEvent] {
        // Like EventKitStore: events without a sync tag are never returned.
        events.values.filter { $0.calendar == calendarID && syncID(fromNotes: $0.event.fields.notes) != nil }
            .map(\.event).sorted { $0.handle < $1.handle }
    }

    func create(_ fields: EventFields, calendarID: String) throws {
        next += 1
        let handle = "new\(next)"
        events[handle] = (calendarID, ExistingEvent(handle: handle, syncID: syncID(fromNotes: fields.notes)!, fields: fields))
        writes.append("create \(fields.title)")
    }

    func update(handle: String, to fields: EventFields) throws {
        events[handle]!.event.fields = fields
        writes.append("update \(fields.title)")
    }

    func remove(handle: String) throws {
        writes.append("remove \(events[handle]!.event.fields.title)")
        events[handle] = nil
    }

    func commit() throws {}
}

final class SyncTests: XCTestCase {
    func fields(_ title: String, id: String) -> EventFields {
        EventFields(title: title, notes: "\(syncTag) \(id)", url: nil, start: Date(timeIntervalSince1970: 0),
                    end: Date(timeIntervalSince1970: 0), isAllDay: true, alarmOffsets: [])
    }

    func testPlan() {
        let desired = [
            DesiredEvent(id: "new.md", fields: fields("New", id: "new.md")),
            DesiredEvent(id: "same.md", fields: fields("Same", id: "same.md")),
            DesiredEvent(id: "changed.md", fields: fields("Changed v2", id: "changed.md")),
            DesiredEvent(id: "dup.md", fields: fields("Dup", id: "dup.md")),
        ]
        let existing = [
            ExistingEvent(handle: "1", syncID: "same.md", fields: fields("Same", id: "same.md")),
            ExistingEvent(handle: "2", syncID: "changed.md", fields: fields("Changed v1", id: "changed.md")),
            ExistingEvent(handle: "3", syncID: "gone.md", fields: fields("Gone", id: "gone.md")),
            ExistingEvent(handle: "4", syncID: "dup.md", fields: fields("Dup old", id: "dup.md")),
            ExistingEvent(handle: "5", syncID: "dup.md", fields: fields("Dup", id: "dup.md")),
        ]
        let plan = makePlan(desired: desired, existing: existing)
        XCTAssertEqual(plan.creates.map(\.id), ["new.md"])
        XCTAssertEqual(plan.updates.map(\.handle), ["2"])
        XCTAssertEqual(Set(plan.removes.map(\.handle)), ["3", "4"])  // gone, plus the stale duplicate
    }

    func testAllDayEndAndAlarmOrderDontCountAsChanges() {
        var a = fields("X", id: "x.md")
        a.alarmOffsets = [-100, -200]
        var b = a
        b.end = a.start.addingTimeInterval(86399)  // how EventKit reports all-day ends
        b.alarmOffsets = [-200, -100]
        XCTAssertEqual(a, b)
        b.start = a.start.addingTimeInterval(86400)
        XCTAssertNotEqual(a, b)
    }

    /// End to end on a temporary vault: create, no-op, edit, remove.
    func testRunSync() throws {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let apps = vault.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: apps.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vault) }
        func write(_ name: String, _ text: String) throws {
            try text.write(to: apps.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(30 * 86400)).prefix(10)
        try write("A.md", "---\ndeadline: \(date)\nstatus: Applied\n---\nbody")
        try write("B.md", "---\ndeadline: \(date)\n---\n")
        try write("notes.txt", "---\ndeadline: \(date)\n---\n")
        try write(".hidden/C.md", "---\ndeadline: \(date)\n---\n")

        let config = Config(vault: vault.path, sources: [Source(folder: "Applications", calendar: "Apps", dateKey: "deadline")],
                            statusIcons: ["Applied": "📨"])
        let store = FakeStore()
        // A manual event in the same calendar must survive everything.
        var manual = fields("Manual", id: "")
        manual.notes = "Added by hand"
        store.events["manual"] = ("Apps", ExistingEvent(handle: "manual", syncID: "", fields: manual))
        func sync() -> SyncSummary { runSync(config: config, store: store, dryRun: false, verbose: false, log: { _ in }) }

        XCTAssertEqual(sync().lines, ["Apps: created 2, updated 0, removed 0"])
        XCTAssertEqual(Set(store.writes), ["create 📨 A", "create B"])

        store.writes = []
        try write("A.md", "---\ndeadline: \(date)\nstatus: Applied\n---\nbody edited")
        XCTAssertEqual(sync().lines, ["Apps: created 0, updated 0, removed 0"])  // body edits: no writes

        try write("A.md", "---\ndeadline: \(date)\nstatus: Interview\n---\n")
        try FileManager.default.removeItem(at: apps.appendingPathComponent("B.md"))
        XCTAssertEqual(sync().lines, ["Apps: created 0, updated 1, removed 1"])
        XCTAssertEqual(store.writes, ["update [Interview] A", "remove B"])
        XCTAssertNotNil(store.events["manual"])

        // Dry run with a missing calendar plans but doesn't write or fail.
        var other = config
        other.sources[0].calendar = "Missing"
        let dry = runSync(config: other, store: store, dryRun: true, verbose: false, log: { _ in })
        XCTAssertEqual(dry.errors, [])
        XCTAssertEqual(dry.lines, ["Missing: would have created 1, updated 0, removed 0"])
    }
}
