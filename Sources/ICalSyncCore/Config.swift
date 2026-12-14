import Foundation

public struct Source: Decodable, Equatable {
    public var folder: String            // vault-relative, subfolders included
    public var calendar: String          // calendar title; must already exist
    public var dateKey: String           // frontmatter property holding the date
    public var filter: [String: String]  // property -> required value
    public var titleTemplate: String

    public init(folder: String, calendar: String, dateKey: String,
                filter: [String: String] = [:], titleTemplate: String = "{icon} {name}") {
        self.folder = folder
        self.calendar = calendar
        self.dateKey = dateKey
        self.filter = filter
        self.titleTemplate = titleTemplate
    }

    enum CodingKeys: String, CodingKey { case folder, calendar, dateKey, filter, titleTemplate }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(folder: try c.decode(String.self, forKey: .folder),
                  calendar: try c.decode(String.self, forKey: .calendar),
                  dateKey: try c.decode(String.self, forKey: .dateKey),
                  filter: try c.decodeIfPresent([String: String].self, forKey: .filter) ?? [:],
                  titleTemplate: try c.decodeIfPresent(String.self, forKey: .titleTemplate) ?? "{icon} {name}")
    }
}

public struct Config: Decodable, Equatable {
    public static let defaultPath = "~/.config/obsidian-ical-sync/config.json"

    public var vault: String
    public var sources: [Source]
    public var statusIcons: [String: String]
    public var hiddenStatuses: Set<String>   // these get no event
    public var silentStatuses: Set<String>   // these get an event, but no alerts
    public var alertDaysBefore: [Int]

    public init(vault: String, sources: [Source], statusIcons: [String: String] = [:],
                hiddenStatuses: Set<String> = [], silentStatuses: Set<String> = [],
                alertDaysBefore: [Int] = []) {
        self.vault = vault
        self.sources = sources
        self.statusIcons = statusIcons
        self.hiddenStatuses = hiddenStatuses
        self.silentStatuses = silentStatuses
        self.alertDaysBefore = alertDaysBefore
    }

    enum CodingKeys: String, CodingKey {
        case vault, sources, statusIcons, hiddenStatuses, silentStatuses, alertDaysBefore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(vault: try c.decode(String.self, forKey: .vault),
                  sources: try c.decode([Source].self, forKey: .sources),
                  statusIcons: try c.decodeIfPresent([String: String].self, forKey: .statusIcons) ?? [:],
                  hiddenStatuses: try c.decodeIfPresent(Set<String>.self, forKey: .hiddenStatuses) ?? [],
                  silentStatuses: try c.decodeIfPresent(Set<String>.self, forKey: .silentStatuses) ?? [],
                  alertDaysBefore: try c.decodeIfPresent([Int].self, forKey: .alertDaysBefore) ?? [])
    }

    public var vaultURL: URL {
        URL(fileURLWithPath: (vault as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    }

    /// The vault's name as Obsidian knows it: its real folder name, even if `vault` is a symlink.
    public var vaultName: String { vaultURL.resolvingSymlinksInPath().lastPathComponent }

    /// Calendar names, in the order they first appear in `sources`.
    public var calendars: [String] {
        var seen = Set<String>()
        return sources.map(\.calendar).filter { seen.insert($0).inserted }
    }

    /// Reads, parses and validates the config file, including that the vault exists.
    public static func load(from path: String) throws -> Config {
        let file = (path as NSString).expandingTildeInPath
        guard let data = FileManager.default.contents(atPath: file) else {
            throw SyncError("Cannot read config at \(file). Copy config.example.json there and edit it.")
        }
        let config = try parse(data, name: file)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: config.vaultURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw SyncError("\(file): vault folder not found: \(config.vaultURL.path)")
        }
        return config
    }

    /// Parses and validates config JSON without touching the file system.
    public static func parse(_ data: Data, name: String = "config") throws -> Config {
        let config: Config
        do {
            config = try JSONDecoder().decode(Config.self, from: data)
        } catch let error as DecodingError {
            throw SyncError("\(name): \(describe(error))")
        } catch {
            throw SyncError("\(name): \(error.localizedDescription)")
        }
        func bad(_ msg: String) -> SyncError { SyncError("\(name): \(msg)") }

        if !(config.vault as NSString).expandingTildeInPath.hasPrefix("/") {
            throw bad("'vault' must be an absolute path (\"~/...\" is fine)")
        }
        if config.sources.isEmpty { throw bad("'sources' is empty; add at least one source") }
        for (i, s) in config.sources.enumerated() {
            if s.folder.hasPrefix("/") || s.folder.split(separator: "/").contains("..") {
                throw bad("sources[\(i)].folder must be a folder inside the vault, got '\(s.folder)'")
            }
            if s.calendar.trimmingCharacters(in: .whitespaces).isEmpty { throw bad("sources[\(i)].calendar is empty") }
            if s.dateKey.trimmingCharacters(in: .whitespaces).isEmpty { throw bad("sources[\(i)].dateKey is empty") }
        }
        if config.alertDaysBefore.contains(where: { $0 < 0 }) {
            throw bad("'alertDaysBefore' must not contain negative numbers")
        }
        return config
    }
}

public struct SyncError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

private func describe(_ error: DecodingError) -> String {
    func path(_ keys: [CodingKey]) -> String {
        keys.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
            .replacingOccurrences(of: ".[", with: "[").trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
    switch error {
    case let .keyNotFound(key, ctx): return "missing '\(path(ctx.codingPath + [key]))'"
    case let .typeMismatch(_, ctx), let .valueNotFound(_, ctx):
        return "wrong type for '\(path(ctx.codingPath))': \(ctx.debugDescription)"
    case let .dataCorrupted(ctx): return "invalid JSON: \(ctx.underlyingError?.localizedDescription ?? ctx.debugDescription)"
    @unknown default: return "\(error)"
    }
}
