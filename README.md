# Memory Atlas

Local-first Mac app, iPhone app and shared Claude/Codex MCP server. Memories are
Markdown files in a vault in iCloud Drive; the Mac app owns that vault, and Claude
and Codex reach it through the app.

## Native Mac app

```sh
./run-native.sh
```

The app is a native window around the browser UI in `static/`, so both look
and behave the same (draggable stars, ⌘K search, ⌘N new note, ⌥⌘N new memory of any type, ⇧⌘O opens the
vault in Finder). It uses the same local Python API and SQLite database as the
Claude/Codex MCP tools, requires macOS 26 or later and Xcode Command Line Tools,
and starts the local service itself if it is not running. The script builds a
`.app` bundle in `dist/` and opens it. The icon is drawn by
`assets/make-icon.swift` into `assets/AppIcon.icns`.

## Everyday notes

- **Atlas first:** the app opens on the star map (Mac and iPhone). Each collection is a constellation in its own
  colour, with lines between its nearest stars, a ring on each member and its name and size above it; stars without
  a ring are Unsorted.
- **Library › Collections:** the Library's *Types / Collections* switch shows your own notes as Today, your
  collections (each with its constellation's colour) and Unsorted. On the iPhone, touch and hold one of your notes to
  move it to another collection.
- **New note:** ⌥Space from any app, ⌘N in the window, the menu-bar ✦, or + on the iPhone. The first line is the
  title, the lines under it the text.
- **Collections sort themselves**, with no AI: a note goes where your notes starting with the same word are
  ("watch Naruto", then "watch One Piece" → *Watch list*); a few starter words (watch, read, buy, call, visit,
  cook, learn, idea…) start a collection; otherwise a shared word (≥ 4 letters) with one collection decides; the Mac
  also tries the closest note in meaning. Moving a note (the collection field in the drawer) teaches the sorter.
  `Groceries: eggs` goes to an existing *Groceries*. The rules are in `atlas.py` `sort_title` and
  `ios/MemoryAtlas/Sorter.swift`, both tested against `tests/sorter_cases.json`. The collection is stored in the
  note's id marker; searching a collection's name lists the whole collection.
- **Checklists:** tick `- [ ]` tasks straight in the memory drawer.
- **Due:** the left panel collects open tasks with `due:YYYY-MM-DD` (overdue, today, this week) or a leading `!`.
- **Pinned:** ★ in the drawer pins a memory to the left panel. *Daily ›* opens today's note, which also shows
  what you, Claude and Codex read or changed that day.
- **Auto-link:** a new memory with no links chosen is connected to its closest matches (≥ 0.8).
- **Health** offers a one-click fix when a project folder moved elsewhere under `~/Documents`.

Tests: `uvx pytest tests`.

## The vault (iCloud Drive)

Every memory is a Markdown file in the vault, organized into `Memories`, `Personal`,
`Rules`, `Playbooks`, `History`, `Documents` and `Notes`, with attachments in
`Attachments` and deleted notes in `.trash`. Related memories are Obsidian
`[[wikilinks]]`. SQLite (`~/Documents/Memory Atlas/memory.sqlite3`) is the search,
graph, MCP and undo index and is refreshed from the files.

The vault lives in iCloud Drive at `iCloud Drive/Memory Atlas`. The one-line file
`~/Documents/Memory Atlas/vault-path` holds its path; without that file the vault is
`~/Documents/Memory Atlas/Vault/`.

With `vault-path` set, **only the desktop app touches the vault on the Mac**. The app starts
`atlas.py serve` itself, and the Claude/Codex MCP server (`atlas.py mcp`) sends every
tool call to the app's `POST /api/tool` at `http://127.0.0.1:8764` instead of opening
the files. If the app isn't running, the MCP server opens it in the background
(`local.memoryatlas.app`) and waits. To use the browser UI, open the app and go to
http://127.0.0.1:8764; `scripts/start.sh` / `scripts/stop.sh` are for the vault-in-Documents
setup only.

Moving the vault: a second line `from <old vault>` in `vault-path` makes the app copy
every missing or newer file into the new vault on its next start, rename the old
folder to `<name> (before iCloud)` and drop that line. The previous vault is kept as
`~/Documents/Memory Atlas/Vault (before iCloud)`. When iCloud leaves conflict copies,
the newest file wins, and a vault that reads as empty or unreadable never deletes
memories.

`python3 atlas.py export-vault` writes every indexed memory out to the vault.

## iPhone app

`ios/` is a SwiftUI app (iOS 18+, `com.example.MemoryAtlas`) that reads and writes the
same Markdown files directly: write notes, read, search, edit, delete and the star map.
In the Library screen, pick the `Memory Atlas` folder in iCloud Drive to share the vault
with the Mac, Claude and Codex; until you do, it keeps a vault on the phone only.

The Xcode project is generated with XcodeGen from `ios/project.yml`. To build and
install on a plugged-in, unlocked iPhone:

```sh
ios/scripts/install-phone.sh
```

It runs `xcodegen generate`, builds with manual signing and installs and launches
the app with `devicectl` (set `DEVICE=<udid>` to choose a phone). Signing uses the
"Memory Atlas Development" provisioning profile (team `YOURTEAMID`), created through
the App Store Connect API with the key in `~/.appstoreconnect/`: `memory-atlas.env`
holds `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_PATH`, and the `.p8` key is in
`private_keys/`. The script picks the profile by name and signs with the
certificate inside it.

**TestFlight** installs and updates the app over the air, with no cable:

```sh
ios/scripts/testflight.sh
```

It archives a Release build with a timestamp build number and uploads it, signing
automatically with the same API key (Apple's cloud-managed distribution
certificate, so nothing extra in the keychain). `DESTINATION=export` writes the
`.ipa` to `ios/build/export` instead of uploading. The app record for
`com.example.MemoryAtlas` has to exist in App Store Connect first; you, as an internal
tester, then get each build without review. Builds expire after 90 days.

## First-time setup

`python3 scripts/install.py` adds the `memory-atlas` stdio MCP server to Claude Code and
Codex and adds a short user-level instruction telling both assistants to use
the shared memory. Existing configuration is backed up before it changes. It also downloads the
potion-base-8M search model (`tokenizer.json`, `model.safetensors`) from Hugging Face into
`~/Documents/Memory Atlas/models/potion-base-8M`; without it search matches words only and
the MCP server says so on stderr. In `~/.claude/CLAUDE.md` it replaces only a `## Memory`
section, up to the next heading, and leaves the rest of the file alone.
Restart Claude Code and Codex after setup.

This environment could not write to the read-only `~/.codex/config.toml`.
Codex is configured for this project in `.codex/config.toml`; to enable it in
all Codex workspaces, run `python3 scripts/install.py` from a normal Terminal session.

## MCP tools

- `memory_search` searches imported and newly saved memories by words and meaning;
  live memories rank above their history logs.
- `memory_brief` returns the most relevant facts about a topic in one compact answer.
- `memory_read` retrieves a note by id or exact title.
- `memory_save` creates or updates a memory and can connect related titles or ids.
- `memory_undo` reverses the latest saved change.

Graph edges, revisions and imported PDF bytes are kept in the SQLite database next to
the indexed note text. The original Obsidian vault (`~/Documents/Obsidian Vault`) is
left intact as an archive.
