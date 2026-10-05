# Memory Atlas

Local-first Mac app and shared Claude/Codex MCP server. The app, memories,
links, document attachments, and undo history stay on this Mac.

## Native Mac app

```sh
./run-native.sh
```

The app is a native window around the browser UI in `static/`, so both look
and behave the same (draggable stars, ⌘K search, ⌘N new memory, ⇧⌘O opens the
vault in Finder). It uses the same local Python API and SQLite database as the
Claude/Codex MCP tools, requires macOS 26 or later and Xcode Command Line Tools,
and starts the local service itself if it is not running. The script builds a
`.app` bundle in `dist/` and opens it. The icon is drawn by
`assets/make-icon.swift` into `assets/AppIcon.icns`. The database lives at `~/Documents/Memory Atlas/memory.sqlite3`.

## Everyday notes

- **Quick capture:** ⌥Space from any app, ⌘⇧N in the window, or the menu-bar ✦. `watchlist: Frieren`
  adds a task to the memory titled *watchlist*; anything else lands in today's daily note.
- **Checklists:** tick `- [ ]` tasks straight in the memory drawer.
- **Due:** the left panel collects open tasks with `due:YYYY-MM-DD` (overdue, today, this week) or a leading `!`.
- **Pinned:** ★ in the drawer pins a memory to the left panel. *Daily ›* opens today's note, which also shows
  what you, Claude and Codex read or changed that day.
- **Auto-link:** a new memory with no links chosen is connected to its closest matches (≥ 0.8).
- **Health** offers a one-click fix when a project folder moved elsewhere under `~/Documents`.

Tests: `uvx pytest tests`.

## Obsidian vault

Atlas keeps human-readable Markdown files in `~/Documents/Memory Atlas/Vault/`,
organized into `Memories`, `Personal`, `Rules`, `Playbooks`, `History`,
`Documents`, and `Notes`, with attachments in `Attachments`. Related memories
are stored as Obsidian `[[wikilinks]]`. The native app can open this folder in
Finder. SQLite remains the fast search, graph, MCP, and undo index; note content
is also written to the Markdown files. Run `python3 atlas.py export-vault` to
materialize existing indexed memories into the vault.

For browser access, run `./start.sh` and open http://127.0.0.1:8764. Stop the
local service with `./stop.sh`.

## First-time setup

`python3 atlas.py import` imports the Obsidian vault into SQLite and creates a
recoverable copy in `~/Documents/Memory Atlas/backups/`. Import is skipped when
the database already has notes. Use `--force` to refresh imported vault items
from the current vault; memories created directly in Atlas are kept.

`python3 install.py` adds the `memory-atlas` stdio MCP server to Claude Code and
Codex and adds a short user-level instruction telling both assistants to use
the shared memory. Existing configuration is backed up before it changes.
Restart Claude Code and Codex after setup.

This environment could not write to the read-only `~/.codex/config.toml`.
Codex is configured for this project in `.codex/config.toml`; to enable it in
all Codex workspaces, run `python3 install.py` from a normal Terminal session.

## MCP tools

- `memory_search` searches imported and newly saved memories by words and meaning;
  live memories rank above their history logs.
- `memory_brief` returns the most relevant facts about a topic in one compact answer.
- `memory_read` retrieves a note by id or exact title.
- `memory_save` creates or updates a memory and can connect related titles or ids.
- `memory_undo` reverses the latest saved change.

All note text, graph edges, revisions, and imported PDF bytes are stored in the
single SQLite database. The original Obsidian vault is left intact as an archive.
