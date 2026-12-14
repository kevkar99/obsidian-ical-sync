# obsidian-ical-sync

[![CI](https://github.com/kevkar99/obsidian-ical-sync/actions/workflows/ci.yml/badge.svg)](https://github.com/kevkar99/obsidian-ical-sync/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/tag/kevkar99/obsidian-ical-sync?label=release)](https://github.com/kevkar99/obsidian-ical-sync/tags)
[![Platform: macOS 14+](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey)](#requirements)
[![Swift 5.10+](https://img.shields.io/badge/Swift-5.10%2B-orange)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

Mirrors dated Obsidian notes into Apple Calendar. Each note in the configured folders that has a
date property gets an event in a calendar of your choice (iCloud, Google, On My Mac or any other
account in Calendar.app), and the event stays in step with the note. When the note changes,
loses its date or is deleted, the event is updated or removed.

![Adding a deadline to a note and moving it to Interview on an Obsidian board; the calendar event appears and updates](docs/demo.gif)

*Giving "Company 5" a deadline creates its event; moving the card to Interview changes the title
from 📝 to 💬. Recorded with sample notes and `--watch --debounce 1`.*

A note called `Job Interview.md`:

```yaml
---
deadline: 2026-12-20
url: https://example.org/position
status: Applied
---
```

becomes an all-day event **📨 Job Interview** on 20 December. Its URL is the `url` property, and its
notes list the note's other properties that have a value, followed by a link that opens the note
in Obsidian. The link uses the vault's name and the note's path inside it, so it also works on
iPhone and iPad if the vault is synced there (iCloud or Obsidian Sync) under the same name.

- Each sync creates, updates or removes only what changed. An event is saved only if its
  title, dates, notes, URL or alerts would actually change, so edits to the note body never
  touch the calendar.
- The tool only touches events it created. Each one ends its notes with a line
  `obsidian-sync: <note path>`, which is how the tool recognises it. Events you add by hand to
  the same calendar are never modified.
- Events are removed when their note is deleted or moved, loses its date, stops matching the
  filter, or gets a hidden status. Past deadlines stay in the calendar.

## Requirements

- macOS 14 or later
- Swift 5.10 or later, from Xcode or the Command Line Tools. If `swift --version` fails,
  install the tools with `xcode-select --install`.
- A calendar for the events, created in Calendar.app beforehand
- An Obsidian vault anywhere on the Mac. It doesn't have to be in iCloud: only the
  "Open note" link on other devices depends on how the vault is synced.

## Install

```bash
git clone https://github.com/kevkar99/obsidian-ical-sync.git
```

```bash
cd obsidian-ical-sync && ./scripts/install.sh
```

The first run builds and installs the binary, creates `~/.config/obsidian-ical-sync/config.json`
from the example, and stops. Edit the config (see [Config](#config)), then run
`./scripts/install.sh` again to start background syncing. From then on, the script:

- builds a release binary and installs it to `~/.local/bin/obsidian-ical-sync`
- installs a launchd agent that runs `obsidian-ical-sync --watch` at login and keeps it running,
  logging to `~/Library/Logs/obsidian-ical-sync.log`
- starts the agent. macOS then asks once for calendar access for *obsidian-ical-sync*.

To check that it works, look at the log:

```bash
tail ~/Library/Logs/obsidian-ical-sync.log
```

It should end with a line per calendar, such as `Applications: created 4, updated 0, removed 0`.
Config and calendar errors show up here too.

If you missed or denied the calendar prompt, turn on *obsidian-ical-sync* in System Settings →
Privacy & Security → Calendars, then run `./scripts/install.sh` again.

Re-run the script after pulling changes: it rebuilds and restarts the agent. After a rebuild,
macOS may ask for calendar access again. Config changes don't need a re-run: they are picked up
within seconds.

## Uninstall

```bash
./scripts/uninstall.sh
```

This stops and removes the background agent and the binary. It leaves these in place:

- the synced events in your calendar. Delete them by hand, or delete the calendar if it only
  holds synced events.
- the config, `~/.config/obsidian-ical-sync/`
- the log, `~/Library/Logs/obsidian-ical-sync.log`

To remove everything:

```bash
rm -r ~/.config/obsidian-ical-sync ~/Library/Logs/obsidian-ical-sync.log
```

To revoke calendar access, use System Settings → Privacy & Security → Calendars.

## Config

`~/.config/obsidian-ical-sync/config.json` (use `--config <path>` to use another file):

```json
{
  "vault": "~/path/to/your/vault",
  "sources": [
    { "folder": "folder/to/sync", "calendar": "Your Calendar", "dateKey": "deadline" }
  ],
  "statusIcons": { "Draft": "📝", "Applied": "📨", "Interview": "💬", "Offer": "🎉" },
  "hiddenStatuses": ["Rejected", "Withdrawn"],
  "silentStatuses": ["Applied"],
  "alertDaysBefore": [7, 1]
}
```

Only `vault` and `sources` are required.

| Key | Meaning |
| --- | --- |
| `vault` | Absolute path to your vault folder (`~` allowed). For an iCloud vault that is `~/Library/Mobile Documents/iCloud~md~obsidian/Documents/<vault name>`. |
| `sources[].folder` | Folder inside the vault, including its subfolders. |
| `sources[].calendar` | Calendar title. It must already exist, and its name must be unique. |
| `sources[].dateKey` | Frontmatter property holding the date. |
| `sources[].filter` | Optional. Only notes whose properties have these exact values, e.g. `{"type": "job"}`. |
| `sources[].titleTemplate` | Optional, default `"{icon} {name}"`. Placeholders: `{icon}`, `{name}` (file name), `{status}`, and any frontmatter key. Separators and spaces left over by empty values are removed. |
| `statusIcons` | Status → emoji. `{icon}` is that emoji, or `[Status]` when the status has none. |
| `hiddenStatuses` | Notes with these statuses get no event. |
| `silentStatuses` | Notes with these statuses get an event, but no alerts. |
| `alertDaysBefore` | Alerts this many days before. All-day events alert at 09:00 on that day; timed events alert relative to the deadline. |

To sync more folders or calendars, add more sources. Several sources can share a calendar:

```json
"sources": [
  { "folder": "Applications", "calendar": "Applications", "dateKey": "deadline" },
  { "folder": "Projects", "calendar": "Projects", "dateKey": "due", "filter": { "type": "deadline" } }
]
```

The status comes from the `status` property and the event URL from `url`. Property names are
case-sensitive, so `Status:` is not read as the status.

**Dates:** `2026-12-20` becomes an all-day event. `2026-12-20T23:59` becomes a 30-minute event
ending at the deadline. A date that doesn't exist, such as `2026-02-30`, is skipped with a
warning naming the note.

## Usage

The binary is in `~/.local/bin`, which is not on the `PATH` by default on macOS. Either call it
as `~/.local/bin/obsidian-ical-sync`, or add the folder to your `PATH` (zsh, the default shell):

```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
```

Then open a new terminal window.

```bash
obsidian-ical-sync              # one sync; prints "created N, updated N, removed N" per calendar
obsidian-ical-sync --dry-run    # show what would change, write nothing
obsidian-ical-sync --verbose    # also explain why notes were skipped
obsidian-ical-sync --watch      # what the background agent runs
obsidian-ical-sync --watch --debounce 1   # react 1 s after the last change instead of 5
```

The tool exits with a non-zero status, and a message, if calendar access, the calendar or the
config is missing. A dry run against a calendar that doesn't exist yet only warns, so you can
preview before creating it.

### How background syncing works

The agent runs `--watch`, which:

1. syncs everything on start
2. watches only the configured source folders and the config file. Five seconds after the
   last change (`--debounce <seconds>` to change it), it syncs again. Changes elsewhere in the
   vault, including `.obsidian`, are ignored.
3. syncs again after the Mac wakes from sleep

The wait lets you finish typing before the calendar is updated. A shorter one feels instant,
but the event may be rewritten several times while you edit a property.

The config is re-read on every sync, so edits take effect within seconds. If the config becomes
invalid, the error is logged and the watcher keeps running until you fix it.

### Hotkey (Shortcuts)

To sync on demand, restart the agent. It syncs immediately on start.

1. In Shortcuts, create a new shortcut with a **Run Shell Script** action:
   ```bash
   launchctl kickstart -k gui/$(id -u)/io.github.kevkar99.obsidian-ical-sync
   ```
2. Turn on **Shortcuts → Settings → Advanced → Allow Running Scripts**.
3. In the shortcut's details, use **Add Keyboard Shortcut** to give it a hotkey. The shortcut
   can also be run from Spotlight by its name.

This restarts the agent instead of running the binary directly, so calendar access only needs
to be granted to obsidian-ical-sync itself. If you run `obsidian-ical-sync` from Terminal or a
script, macOS asks for access on behalf of that app (Terminal, Shortcuts) instead.

## Design

**The vault is the source of truth; the calendar is a view of it.** Every sync does the same
four steps:

1. Read the frontmatter of every note in the source folders.
2. Turn each note into the event it *should* have: title, dates, notes, URL and alerts.
3. Fetch the calendar's events that carry an `obsidian-sync:` line, and match them to notes by
   path.
4. Create, update or remove only where the two differ.

Choices and trade-offs:

- **No state file.** The `obsidian-sync: <note path>` line in each event's notes is the only
  record of which events belong to the tool. There's no database to get out of step, and
  deleting the calendar or the tool loses nothing that can't be rebuilt. The cost: a renamed
  note looks like a deleted note plus a new one, so it gets a new event.
- **Idempotent.** An event is saved only when a mapped field differs, so running the sync twice
  writes nothing the second time, and editing a note's body never touches the calendar. The
  comparison ignores what EventKit normalises on its own: all-day end times, alarm order and
  sub-second dates.
- **Diff per calendar, not per source.** Sources that share a calendar are compared together,
  so one source never removes another's events. Duplicate events for the same note, for example
  after a crash, are cleaned up.
- **A fixed query window.** EventKit searches at most four years at a time, so the tool looks
  1 year back and 3 years ahead, and skips notes outside that window. Otherwise it couldn't find
  their events again, and would create a duplicate on every run.
- **The watcher re-runs a full sync.** Instead of working out which notes changed, any change in
  a source folder triggers a full sync 5 seconds later (configurable). Reading a few hundred small files takes
  milliseconds, and this handles renames, moves and dropped file events with no special cases.
- **Testable core.** All logic lives in the `ICalSyncCore` library, behind an `EventStore`
  protocol. The tests run against a fake store, without EventKit or calendar access. The
  executable only adds the EventKit store, the command-line interface and the watcher.
- **Permissions under launchd.** A command-line tool has no app bundle, so an `Info.plist` with a
  bundle id and usage description is embedded in the binary. This lets the calendar permission
  prompt appear when the tool runs as a background agent. The hotkey restarts that agent instead
  of running a second copy, so only one process ever needs calendar access.

## Caveats

- The Mac must be awake to sync. Changes made on other devices sync once the vault has synced
  to this Mac and the watcher sees them.
- With iCloud's "Optimize Mac Storage", a note that is only in iCloud may not be readable while
  the Mac is offline. Its event is then removed, and re-created once the note can be read again.
  To avoid this, keep the vault downloaded (in Finder, right-click the vault folder → Keep
  Downloaded).
- A renamed or moved note gets a new event, and the old event is removed.
- The tool only looks at events from 1 year back to 3 years ahead, an EventKit limit. Notes
  dated outside that window are skipped, and their old events aren't removed.
- If you point a source at a different calendar, events in the old calendar are left behind.
  Delete them by hand.
- Edits in Calendar.app to a synced event's title, dates, notes, URL or alerts are overwritten
  on the next sync; change the note instead. Other fields, such as location, are kept.
- Don't delete the `obsidian-sync:` line from an event's notes. Without it, the event is no
  longer recognised: it is left alone, and the next sync creates a new one for the note.
- Event notes contain the note's properties, its path in the vault and the vault's name. Anyone
  you share the calendar with can read them. They can't open the note, because the link only
  works on devices that have the vault.
- Frontmatter is read with a simple parser, not a full YAML parser. Single-line values and lists
  (`[a, b]` or one `- item` per line) are read; lists become `a, b`. Nested values are skipped.
  A filter on a list property must match the whole joined text, e.g. `"tags": "job, remote"`.
- Timed deadlines (`2026-12-20T23:59`) are read in the Mac's current time zone, because
  Obsidian doesn't store one. A deadline in another time zone, e.g. 23:59 in Boston, needs to be
  converted to your local time. When you travel, the next sync moves timed events to the same
  clock time in the new zone. All-day deadlines are not affected.

## Development

```bash
swift test
```

The parsing, mapping and diff logic lives in the `ICalSyncCore` library and is tested against a
fake event store. EventKit and the watcher live in the `obsidian-ical-sync` executable.

## License

MIT
