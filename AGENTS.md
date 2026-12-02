# Memory Atlas — notes for coding agents

- Python side: `atlas.py` and `semantic.py`, standard library only, must run on Python 3.9.
- Run `uvx pytest tests` (or `pytest tests`) after every change; add a test for new behaviour.
- Never point tests or manual runs at a real vault: set `MEMORY_ATLAS_HOME` to a temporary folder.
- Sorting rules live in two places, `atlas.py` (`sort_title`) and `ios/MemoryAtlas/Sorter.swift`; change both and add a case to `tests/sorter_cases.json`.
- stdout of `atlas.py mcp` is the MCP protocol channel: log to stderr only.
