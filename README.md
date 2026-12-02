# Memory Atlas

A local-first memory for you and your AI assistants. Notes and memories are plain Markdown files in a
folder you own (optionally in iCloud Drive). A small SQLite index makes them searchable by words and by
meaning, and an [MCP](https://modelcontextprotocol.io) server lets Claude Code and Codex search and save
the same memories you see in the app.

![The Atlas view: collections drawn as constellations](docs/atlas.png)

- **Mac app**: a native SwiftUI window around the web UI, with a global ⌥Space quick note and a menu-bar item.
- **iPhone app**: SwiftUI, reads and writes the same Markdown files through iCloud Drive.
- **MCP server**: `memory_search`, `memory_brief`, `memory_read`, `memory_save`, `memory_undo`.
- **No dependencies**: the Python side is standard library only (3.9+), including the embedding model loader.

## How it fits together

```mermaid
flowchart LR
  subgraph Mac
    App["Mac app (SwiftUI + WKWebView)"] --> Server["atlas.py serve<br/>HTTP API + web UI"]
    MCP["atlas.py mcp<br/>(stdio)"] -->|"POST /api/tool"| Server
    Server --> DB[("SQLite<br/>FTS5 + vectors")]
  end
  Claude["Claude Code / Codex"] --> MCP
  Server <--> Vault[["Markdown vault<br/>(iCloud Drive)"]]
  Phone["iPhone app"] <--> Vault
```

- The **vault** of Markdown files is the source of truth. SQLite is only an index (full-text search with FTS5,
  meaning-based search with embeddings, links, revisions for undo) and is rebuilt from the files.
- **Search** fuses keyword results (bm25) and meaning results (cosine similarity on
  [potion-base-8M](https://huggingface.co/minishlab/potion-base-8M) static embeddings) with reciprocal rank fusion.
  The model is loaded with a small pure-Python reader in `semantic.py`; no PyTorch or NumPy.
- **Sorting** of personal notes into collections uses simple rules, no AI. The same rules exist in Python
  (`atlas.py`) and Swift (`ios/MemoryAtlas/Sorter.swift`) and both are tested against `tests/sorter_cases.json`.

## Try it in two minutes (no Xcode needed)

```sh
git clone https://github.com/AsadSi/memory-atlas-app.git && cd memory-atlas-app
export MEMORY_ATLAS_HOME=/tmp/memory-atlas-demo   # keep the demo away from ~/Documents
python3 atlas.py serve                           # then open http://127.0.0.1:8764
```

To try meaning-based search too, download the model (30 MB) into that folder first:

```sh
python3 -c "import sys; sys.path.insert(0, 'scripts'); import install; install.install_model()"
```

To use it from Claude Code with the same demo data:

```sh
claude mcp add memory-atlas -e MEMORY_ATLAS_HOME=/tmp/memory-atlas-demo -- python3 "$PWD/atlas.py" mcp
```

## Install for real

`python3 scripts/install.py` downloads the search model, adds the `memory-atlas` MCP server to Claude Code
(`~/.claude.json`) and Codex (`~/.codex/config.toml`), and adds a short instruction to `~/.claude/CLAUDE.md`
and `~/.codex/AGENTS.md` telling both assistants to use it. Every file it changes is backed up first
(`*.memory-atlas-<date>.bak`). Data lives in `~/Documents/Memory Atlas` unless `MEMORY_ATLAS_HOME` says otherwise.

## Mac app

Needs macOS 26 or later and **full Xcode** (the Command Line Tools alone can't build it: they lack the
SwiftUI macro plugin).

```sh
./run-native.sh
```

It builds `dist/Memory Atlas.app` with Swift Package Manager, starts the local service and opens the app.
Shortcuts: ⌥Space new note from any app, ⌘K search, ⌘N new note, ⌥⌘N new memory of any type, ⇧⌘O open the vault.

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

`ios/` is a SwiftUI app (iOS 18+) that reads and writes the same Markdown files directly: write notes, read,
search, edit, delete and the star map. In the Library screen, pick the `Memory Atlas` folder in iCloud Drive to
share the vault with the Mac; until you do, it keeps a vault on the phone only.

The Xcode project is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen) from `ios/project.yml`.
To run it yourself, open `ios/MemoryAtlas.xcodeproj`, pick your team under *Signing & Capabilities* and change
the bundle id from `com.example.MemoryAtlas` to one of yours.

The scripts take your signing details from the environment:

```sh
# Build and install on a plugged-in, unlocked iPhone (needs a development provisioning profile)
TEAM_ID=ABCDE12345 BUNDLE_ID=com.you.MemoryAtlas PROFILE_NAME="Memory Atlas Development" ios/scripts/install-phone.sh

# Archive and upload to TestFlight with an App Store Connect API key
# (ASC_ENV is a shell file that sets ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH)
TEAM_ID=ABCDE12345 BUNDLE_ID=com.you.MemoryAtlas ASC_ENV=~/.appstoreconnect/memory-atlas.env ios/scripts/testflight.sh
```

`DESTINATION=export` makes `testflight.sh` write the `.ipa` to `ios/build/export` instead of uploading.

## MCP tools

- `memory_search` searches by words and meaning; live memories rank above their history logs.
- `memory_brief` returns the most relevant facts about a topic in one compact answer.
- `memory_read` reads a note by id or exact title, in pages for long notes.
- `memory_save` creates or updates a memory and can link related titles or ids.
- `memory_undo` reverses the latest saved change.

Every call is logged with the assistant that made it, so the app's *Changes* view and the daily note show
what Claude or Codex read or changed.

## Project layout

| Path | What it is |
| --- | --- |
| `atlas.py` | HTTP API, web UI server, MCP server, vault sync, sorting, undo |
| `semantic.py` | Pure-Python embedding model reader and meaning-based search |
| `static/` | Web UI (plain HTML, CSS and JavaScript), also shown inside the Mac app |
| `Sources/MemoryAtlasApp/` | Mac app (SwiftUI + WKWebView) |
| `ios/` | iPhone app (SwiftUI), its tests and build scripts |
| `scripts/` | Installer, Mac app build, start/stop for the browser-only setup |
| `tests/` | pytest suite and the sorter cases shared with the iPhone tests |

## Contributing

Issues and pull requests are welcome. Run the tests before you open one:

```sh
uvx pytest tests          # or: pip install pytest && pytest tests
```

Tests that need the search model are skipped unless it is installed; set `MEMORY_ATLAS_TEST_MODELS` to a folder
holding `potion-base-8M/` to run them. If you change the sorting rules, change `atlas.py` and `Sorter.swift`
together and add a case to `tests/sorter_cases.json`.

Known limits, and good places to start:

- With the vault in iCloud, the MCP server only works while the Mac app runs, because only the app writes the
  vault on the Mac. A safe way for the MCP server to write directly would remove that.
- There is no app for Windows or Linux, though `atlas.py serve` and the web UI run anywhere Python does.
- Personal notes and assistant memory share one vault; there is no way yet to keep some notes away from assistants.
- The iPhone app has no embeddings, so its search and link suggestions use words only.

## License

[MIT](LICENSE)
