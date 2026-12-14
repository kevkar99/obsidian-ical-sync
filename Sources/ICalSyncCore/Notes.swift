import Foundation

// MARK: - Frontmatter

/// Plain `key: value` lines between the leading `---` fences, in order. Surrounding quotes are
/// stripped. Lists, either `[a, b]` or one `- item` per line under the key, become "a, b".
/// Nested values and comments are ignored. Deliberately not a YAML parser.
public func parseFrontmatterPairs(_ text: String) -> [(key: String, value: String)] {
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    guard let first = lines.first,
          first.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespaces)) == "---"
    else { return [] }
    var pairs: [(key: String, value: String)] = []
    var listItems: [String]? = nil  // items of a block list under the last key, if it had no value
    func endList() {
        if let items = listItems, !items.isEmpty { pairs[pairs.count - 1].value = items.joined(separator: ", ") }
        listItems = nil
    }
    for line in lines.dropFirst() {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed == "---" { endList(); return pairs }
        if listItems != nil, trimmed.hasPrefix("- ") || trimmed == "-" {
            let item = unquote(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
            if !item.isEmpty { listItems?.append(item) }
            continue
        }
        guard let c = line.first, !" \t-#".contains(c), let colon = line.firstIndex(of: ":") else { continue }
        endList()
        let key = line[..<colon].trimmingCharacters(in: .whitespaces)
        var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("["), value.hasSuffix("]") {
            value = value.dropFirst().dropLast().split(separator: ",")
                .map { unquote($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
                .joined(separator: ", ")
        } else {
            value = unquote(value)
        }
        guard !key.isEmpty else { continue }
        pairs.append((key, value))
        if value.isEmpty { listItems = [] }
    }
    return []  // no closing fence, so not frontmatter
}

private func unquote(_ s: String) -> String {
    if s.count >= 2, let q = s.first, "\"'".contains(q), s.last == q { return String(s.dropFirst().dropLast()) }
    return s
}

public func parseFrontmatter(_ text: String) -> [String: String] {
    Dictionary(parseFrontmatterPairs(text), uniquingKeysWith: { _, last in last })
}

// MARK: - Dates

public struct Due: Equatable {
    public var date: Date    // local midnight for all-day, otherwise the deadline itself
    public var hasTime: Bool
}

private let datePattern = try! NSRegularExpression(
    pattern: #"^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::\d{2})?)?$"#)

/// "2026-12-20" (all-day) or "2026-12-20T23:59" (timed, local time). Returns nil for anything
/// else, including dates that don't exist (Feb 30, 25:00): they are never rolled over.
public func parseDue(_ string: String, calendar: Calendar = .current) -> Due? {
    let s = string.trimmingCharacters(in: .whitespaces) as NSString
    guard let m = datePattern.firstMatch(in: s as String, range: NSRange(location: 0, length: s.length)) else {
        return nil
    }
    func num(_ i: Int) -> Int? {
        let r = m.range(at: i)
        return r.location == NSNotFound ? nil : Int(s.substring(with: r))
    }
    var dc = DateComponents(year: num(1), month: num(2), day: num(3), hour: num(4) ?? 0, minute: num(5) ?? 0)
    dc.calendar = calendar
    guard dc.isValidDate, let date = dc.date else { return nil }
    return Due(date: date, hasTime: num(4) != nil)
}

// MARK: - Notes -> events

public let syncTag = "obsidian-sync:"

/// What a managed event should look like. Compared with the event in the calendar to decide
/// whether anything needs saving.
public struct EventFields: Equatable {
    public var title: String
    public var notes: String
    public var url: URL?
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var alarmOffsets: [TimeInterval]  // relative to start

    public init(title: String, notes: String, url: URL?, start: Date, end: Date,
                isAllDay: Bool, alarmOffsets: [TimeInterval]) {
        self.title = title
        self.notes = notes
        self.url = url
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.alarmOffsets = alarmOffsets
    }

    public static func == (a: Self, b: Self) -> Bool {
        func same(_ x: Date, _ y: Date) -> Bool { abs(x.timeIntervalSince(y)) < 1 }
        return a.title == b.title && a.notes == b.notes && a.url == b.url
            && a.isAllDay == b.isAllDay && same(a.start, b.start)
            && (a.isAllDay || same(a.end, b.end))  // EventKit reports all-day ends as 23:59:59
            && a.alarmOffsets.sorted() == b.alarmOffsets.sorted()
    }
}

public struct DesiredEvent: Equatable {
    public var id: String  // vault-relative note path
    public var fields: EventFields
}

public enum NoteResult: Equatable {
    case event(DesiredEvent)
    case skip(String)     // expected, shown with --verbose
    case invalid(String)  // a problem with the note, always shown
}

/// Turns one note into the event it should have, or the reason it has none.
/// `order` is the order of the keys in the note, used to list its properties in the event notes.
public func desiredEvent(path: String, props: [String: String], order: [String] = [], source: Source,
                         config: Config, window: DateInterval, calendar: Calendar = .current) -> NoteResult {
    guard matchesFilter(props, source.filter) else { return .skip("doesn't match filter") }
    let raw = props[source.dateKey] ?? ""
    if raw.isEmpty { return .skip("no '\(source.dateKey)'") }
    guard let due = parseDue(raw, calendar: calendar) else {
        return .invalid("\(path): invalid \(source.dateKey) '\(raw)' (use YYYY-MM-DD or YYYY-MM-DDTHH:MM)")
    }
    let status = props["status"] ?? ""
    if config.hiddenStatuses.contains(status) { return .skip("status '\(status)' is hidden") }
    // Events outside the window can't be found again on the next run, so they'd be duplicated.
    guard window.contains(due.date) else { return .skip("date outside the sync window") }

    let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    // Timed deadlines become a 30-min block ending at the deadline.
    let start = due.hasTime ? due.date.addingTimeInterval(-30 * 60) : due.date
    let alarms: [TimeInterval] = config.silentStatuses.contains(status) ? [] : config.alertDaysBefore.map {
        // All-day: 09:00 on that day. Timed: that many days before the deadline (start + 30 min).
        TimeInterval(-$0 * 86400) + (due.hasTime ? 30 * 60 : 9 * 3600)
    }
    // Every property with a value except the date, in note order. Then the link to the note and
    // the tag that marks the event as one this tool manages.
    let keys = order.filter { props[$0] != nil } + props.keys.filter { !order.contains($0) }.sorted()
    var seen = Set<String>()
    let details = keys.filter { seen.insert($0).inserted && $0 != source.dateKey && !(props[$0] ?? "").isEmpty }
        .map { "\($0): \(props[$0]!)" }
    let footer = "Open note: \(obsidianLink(vault: config.vaultName, path: path))\n\(syncTag) \(path)"
    let notes = details.isEmpty ? footer : details.joined(separator: "\n") + "\n\n" + footer
    let url = props["url"].flatMap { $0.isEmpty ? nil : URL(string: $0) }

    return .event(DesiredEvent(id: path, fields: EventFields(
        title: renderTitle(source.titleTemplate, name: name, props: props, statusIcons: config.statusIcons),
        notes: notes, url: url, start: start, end: due.hasTime ? due.date : start,
        isAllDay: !due.hasTime, alarmOffsets: alarms.sorted())))
}

public func matchesFilter(_ props: [String: String], _ filter: [String: String]) -> Bool {
    filter.allSatisfy { props[$0.key] == $0.value }
}

private let separators: Set<String> = ["·", "-", "–", "—", "|", ":", ",", "/"]
private let placeholder = try! NSRegularExpression(pattern: #"\{([^{}]+)\}"#)

/// Fills `{icon}`, `{name}`, `{status}` and any frontmatter key. `{icon}` is the status emoji,
/// or `[Status]` when there is none. Separators and spaces left over by empty values are removed.
public func renderTitle(_ template: String, name: String, props: [String: String],
                        statusIcons: [String: String]) -> String {
    let status = props["status"] ?? ""
    var values = props
    values["name"] = name
    values["status"] = status
    values["icon"] = statusIcons[status] ?? (status.isEmpty ? "" : "[\(status)]")

    let ns = template as NSString
    var out = ""
    var last = 0
    for m in placeholder.matches(in: template, range: NSRange(location: 0, length: ns.length)) {
        out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
        out += values[ns.substring(with: m.range(at: 1))] ?? ""
        last = m.range.location + m.range.length
    }
    out += ns.substring(from: last)

    var words: [String] = []
    for word in out.split(whereSeparator: \.isWhitespace).map(String.init) {
        if separators.contains(word), words.isEmpty || separators.contains(words.last!) { continue }
        words.append(word)
    }
    while let w = words.last, separators.contains(w) { words.removeLast() }
    return words.joined(separator: " ")
}

/// `obsidian://open?vault=…&file=…`, percent-encoding everything but unreserved ASCII.
public func obsidianLink(vault: String, path: String) -> String {
    let allowed = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
    let file = path.hasSuffix(".md") ? String(path.dropLast(3)) : path
    return "obsidian://open?vault=\(enc(vault))&file=\(enc(file))"
}

/// The note path stored after the sync tag, or nil for events this tool doesn't own.
public func syncID(fromNotes notes: String?) -> String? {
    guard let notes, let r = notes.range(of: syncTag, options: .backwards) else { return nil }
    let id = notes[r.upperBound...].prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
    return id.isEmpty ? nil : id
}

// MARK: - Scanning

/// Frontmatter of every `.md` note under the source folder, keyed by vault-relative path.
/// Hidden files and folders are skipped.
public func scanNotes(vault: URL, folder: String) throws -> [(path: String, props: [String: String], order: [String])] {
    let base = vault.resolvingSymlinksInPath().path
    let dir = vault.appendingPathComponent(folder).resolvingSymlinksInPath()
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
        throw SyncError("Folder not found in vault: '\(folder)'")
    }
    guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return [] }
    var out: [(String, [String: String], [String])] = []
    for case let file as URL in walker where file.pathExtension == "md" {
        let full = file.resolvingSymlinksInPath().path
        guard full.hasPrefix(base + "/"), let text = try? String(contentsOfFile: full, encoding: .utf8) else { continue }
        let pairs = parseFrontmatterPairs(text)
        out.append((String(full.dropFirst(base.count + 1)),
                    Dictionary(pairs, uniquingKeysWith: { _, last in last }), pairs.map(\.key)))
    }
    return out.sorted { $0.0 < $1.0 }
}
