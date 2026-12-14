# obsidian-ical-sync

macOS CLI that mirrors dated Obsidian notes into Apple Calendar via EventKit. See README.md for
behaviour and config.

## Commands

```bash
swift build            # debug build
swift test             # unit tests (no EventKit needed)
swift build -c release # what scripts/install.sh uses
```

## Layout

- `Sources/ICalSyncCore/`: all logic, testable without EventKit.
  - `Config.swift`: load and validate the config.
  - `Notes.swift`: frontmatter, dates, titles, note → event.
  - `Sync.swift`: `EventStore` protocol, diff, `runSync`.
- `Sources/obsidian-ical-sync/`: `main.swift` (CLI + EventKit store), `Watch.swift` (`--watch`),
  and the `Info.plist` embedded via `-sectcreate`.
- `Tests/ICalSyncCoreTests/`: one test file, using a fake `EventStore`.

## Rules

- Keep it small and readable, with no third-party dependencies. Propose changes before
  building, and ask before adding features.
- Never touch the user's real calendars. Test logic through the fake store. For end-to-end
  checks, use a sample vault in a temp folder with `--dry-run`.
- Don't change the bundle id / launchd label `io.github.kevkar99.obsidian-ical-sync`: changing it
  resets every user's calendar permission and orphans the installed agent.
- Don't change the `obsidian-sync: <note path>` line at the end of event notes. It is how the
  tool recognises its events; changing it duplicates everyone's events.
- Only save an event when a mapped field differs (`EventFields ==`), so edits to note bodies
  cause no calendar writes.
- `--watch` deliberately re-runs a full sync, debounced (5 s by default, `--debounce`), on any
  relevant change. It only watches source folders and the config file. Don't add per-note
  incremental logic.
- Update README.md, including Caveats, when behaviour changes.
