#!/usr/bin/env python3
"""Memory Atlas: local searchable memory UI and stdio MCP server."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import mimetypes
import os
import re
import shutil
import sqlite3
import sys
import threading
import time
from datetime import date, datetime, time as dtime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlparse

import semantic

ROOT = Path(__file__).resolve().parent
DATA_DIR = Path(os.environ.get("MEMORY_ATLAS_HOME", Path.home() / "Documents" / "Memory Atlas"))
DB_PATH = DATA_DIR / "memory.sqlite3"
# The vault can live elsewhere (e.g. iCloud Drive): the path is in a one-line file next to the database.
# When it is set, only the desktop app touches the vault, and Claude and Codex reach it through the app.
VAULT_SETTING = DATA_DIR / "vault-path"
ATLAS_VAULT = Path(VAULT_SETTING.read_text().split("\n")[0].strip()).expanduser() if VAULT_SETTING.is_file() else DATA_DIR / "Vault"
TRASH = ATLAS_VAULT / ".trash"  # Obsidian's own vault trash folder, so both apps agree on where deleted notes go
STATE = ATLAS_VAULT / ".atlas" / "state.json"  # pins and Health dismissals, shared with the iPhone app
VAULT = Path.home() / "Documents" / "Obsidian Vault"
SCHEMA = """
PRAGMA foreign_keys=ON;
CREATE TABLE IF NOT EXISTS notes (
 id TEXT PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL DEFAULT '',
 kind TEXT NOT NULL DEFAULT 'note', source TEXT, source_key TEXT UNIQUE,
 mime TEXT, attachment BLOB, created_at TEXT NOT NULL, updated_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS edges (
 source_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
 target_id TEXT NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
 label TEXT NOT NULL DEFAULT 'related', PRIMARY KEY(source_id,target_id,label)
);
CREATE TABLE IF NOT EXISTS revisions (
 id INTEGER PRIMARY KEY AUTOINCREMENT, note_id TEXT NOT NULL,
 snapshot TEXT NOT NULL, changed_at TEXT NOT NULL, action TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS activity (
 id INTEGER PRIMARY KEY AUTOINCREMENT, note_id TEXT NOT NULL,
 changed_at TEXT NOT NULL, action TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS access (
 id INTEGER PRIMARY KEY AUTOINCREMENT, note_id TEXT NOT NULL, at TEXT NOT NULL,
 agent TEXT NOT NULL, session TEXT, action TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS dismissed (key TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS pinned (note_id TEXT PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE);
CREATE VIRTUAL TABLE IF NOT EXISTS note_search USING fts5(note_id UNINDEXED,title,body,kind,collection);
"""


def now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def connect():
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(DB_PATH, timeout=10)
    db.row_factory = sqlite3.Row
    db.executescript(SCHEMA)
    if "agent" not in {r[1] for r in db.execute("PRAGMA table_info(activity)")}:
        db.execute("ALTER TABLE activity ADD COLUMN agent TEXT"); db.execute("ALTER TABLE activity ADD COLUMN session TEXT")
    if "collection" not in {r[1] for r in db.execute("PRAGMA table_info(notes)")}:
        db.execute("ALTER TABLE notes ADD COLUMN collection TEXT")
    if "collection" not in {r[1] for r in db.execute("PRAGMA table_info(note_search)")}:
        # The search index is rebuilt from the notes, so an older one without the collection column is replaced.
        db.execute("DROP TABLE note_search")
        db.execute("CREATE VIRTUAL TABLE note_search USING fts5(note_id UNINDEXED,title,body,kind,collection)")
        db.execute("INSERT INTO note_search(note_id,title,body,kind,collection) SELECT id,title,body,kind,collection FROM notes")
        db.commit()
    return db


# Who is acting: the browser/app user by default; the MCP server switches this to Claude or Codex on initialize.
AGENT = {"name": "you", "session": None}
MAX_READ = 12000
# Question words carry no meaning for keyword search; left in, "how should I commit" demands "how" in the note.
STOPWORDS = set("a an and are as at be by can do does for from how i in is it me my of on or should the to was what when where which who why will with you your".split())


def log_access(db, ids, action):
    stamp = now()
    db.executemany("INSERT INTO access(note_id,at,agent,session,action) VALUES(?,?,?,?,?)", [(i, stamp, AGENT["name"], AGENT["session"], action) for i in ids])
    db.commit()


def slug(s: str) -> str:
    base = re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")[:72]
    return base or "memory"


def kind_for(path: Path) -> str:
    p = str(path).lower()
    if "4 memory (live)" in p or "/memory/" in p: return "memory"
    if "6 history" in p or "memory-history" in p: return "history"
    if "2 rules" in p: return "rule"
    if "3 playbook" in p: return "playbook"
    if "5 my notes" in p: return "personal"
    if path.suffix.lower() in {".pdf", ".html"}: return "document"
    return "note"


def snapshot(db, row):
    data={k:row[k] for k in ("title","body","kind","collection")}
    data["edges"]=[dict(x) for x in db.execute("SELECT target_id,label FROM edges WHERE source_id=?",(row["id"],))]
    return json.dumps(data,ensure_ascii=False)


def upsert_note(db, title, body, kind="note", source=None, source_key=None, mime=None, attachment=None, note_id=None, action="create", collection=None):
    stamp = now()
    note_id = note_id or ("n-" + hashlib.sha1((source_key or title + stamp).encode()).hexdigest()[:14])
    old = db.execute("SELECT * FROM notes WHERE id=?", (note_id,)).fetchone()
    if old:
        if action != "import":
            db.execute("INSERT INTO revisions(note_id,snapshot,changed_at,action) VALUES(?,?,?,?)", (note_id, snapshot(db,old), stamp, action))
        db.execute("UPDATE notes SET title=?,body=?,kind=?,collection=?,source=COALESCE(?,source),mime=COALESCE(?,mime),attachment=COALESCE(?,attachment),updated_at=? WHERE id=?", (title, body, kind, collection, source, mime, attachment, stamp, note_id))
    else:
        db.execute("INSERT INTO notes(id,title,body,kind,collection,source,source_key,mime,attachment,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?)", (note_id,title,body,kind,collection,source,source_key,mime,attachment,stamp,stamp))
        if action != "import": db.execute("INSERT INTO revisions(note_id,snapshot,changed_at,action) VALUES(?,?,?, 'create')", (note_id, json.dumps({"_deleted": True}), stamp))
    if action != "import": db.execute("INSERT INTO activity(note_id,changed_at,action,agent,session) VALUES(?,?,?,?,?)", (note_id,stamp,action,AGENT["name"],AGENT["session"]))
    index_note(db, note_id, title, body, kind, collection)
    return note_id


def index_note(db, note_id, title, body, kind, collection):
    db.execute("DELETE FROM note_search WHERE note_id=?", (note_id,))
    db.execute("INSERT INTO note_search(note_id,title,body,kind,collection) VALUES(?,?,?,?,?)", (note_id,title,body,kind,collection or ""))


# Personal notes sort themselves into collections, by plain rules that learn from where your notes already are.
# ios/MemoryAtlas/Sorter.swift applies the same rules on the phone; tests/sorter_cases.json keeps the two in step.
FILLER = set("i to need want must should remember maybe also and the a an please todo".split())
STARTERS = {"watch": "Watch list", "read": "Reading list", "buy": "Shopping", "listen": "Listen list", "call": "To contact",
            "email": "To contact", "visit": "Places", "cook": "Recipes", "recipe": "Recipes", "learn": "To learn", "idea": "Ideas"}
# Words too common to say what a note is about, so two notes sharing one are not a group.
COMMON = set("this that with have from about when what will just like some them they then there your into over more really today tomorrow week next after before thing things stuff".split())


def words(text):
    return re.findall(r"[^\W_]+", text.lower())


def keywords(title):
    """The words that say what a note is about, in order, once each."""
    out = []
    for w in words(title):
        if len(w) >= 4 and w not in FILLER and w not in COMMON and w not in out: out.append(w)
    return out


def lead_word(title):
    """The first word that says what the note is about: "I want to watch Naruto" -> "watch"."""
    return next((w for w in words(title) if w not in FILLER), None)


def sort_title(title, sorted_notes):
    """Which collection a note titled `title` belongs in, given (title, collection) of notes already sorted. None: Unsorted."""
    names = {c.lower(): c for _t, c in sorted_notes}
    head, colon, _rest = title.partition(":")
    if colon and head.strip().lower() in names: return names[head.strip().lower()]
    # A title that is a collection's name, spaces aside: "watchlist" joins Watch list.
    squashed = {"".join(words(c)): c for c in names.values()}
    if "".join(words(title)) in squashed: return squashed["".join(words(title))]
    lead = lead_word(title)
    if lead:
        # Learned: where your notes starting with the same word went. Moving a note teaches this right away.
        counts = {}
        for t, c in sorted_notes:
            if lead_word(t) == lead: counts[c] = counts.get(c, 0) + 1
        if counts: return sorted(counts.items(), key=lambda x: (-x[1], x[0].lower()))[0][0]
        if lead in STARTERS: return STARTERS[lead]
    # Shared words: "Naruto episode 5" joins the collection that already has "Watch Naruto".
    mine = set(keywords(title))
    score = {}
    for t, c in sorted_notes: score.setdefault(c, set()).update(mine & set(words(t)))
    ranked = sorted(((len(v), c) for c, v in score.items() if v), key=lambda x: (-x[0], x[1].lower()))
    if ranked and (len(ranked) == 1 or ranked[0][0] > ranked[1][0]): return ranked[0][1]
    return None


def group_title(title, unsorted):
    """When nothing fits, a new collection for this note and the Unsorted notes it shares words with:
    "haya is cool" and "I love haya" -> Haya. `unsorted` is (id, title). Returns (name, ids of those notes) or None."""
    mine = keywords(title)
    shared = [w for w in mine if any(w in keywords(t) for _i, t in unsorted)]
    if not shared: return None
    # The words most shared with one other note name the collection; the notes holding all of them join it.
    best = max((([w for w in shared if w in keywords(t)]) for _i, t in unsorted), key=len)
    members = [i for i, t in unsorted if set(best) <= set(keywords(t))]
    return " ".join(w[:1].upper() + w[1:] for w in best), members


def sort_note(db, title, body, note_id=None):
    """sort_title over the personal notes, then, on the Mac only, the closest note in meaning."""
    rows = db.execute("SELECT id,title,collection FROM notes WHERE kind='personal' AND collection IS NOT NULL AND collection!='' AND id!=?", (note_id or "",)).fetchall()
    found = sort_title(title, [(r["title"], r["collection"]) for r in rows])
    if found or not rows: return found
    near = semantic.closest(db, DATA_DIR, title + ". " + (body or ""), {r["id"] for r in rows})
    return next((r["collection"] for r in rows if r["id"] == near), None)


def import_vault(force=False):
    if not VAULT.exists():
        raise SystemExit(f"Vault not found: {VAULT}")
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    backup_dir = DATA_DIR / "backups"
    backup_dir.mkdir(exist_ok=True)
    backup = backup_dir / ("obsidian-vault-" + datetime.now().strftime("%Y%m%d-%H%M%S"))
    if not any(backup_dir.glob("obsidian-vault-*")):
        shutil.copytree(VAULT, backup, symlinks=False, ignore=shutil.ignore_patterns(".obsidian"))
    db = connect()
    count_before = db.execute("SELECT count(*) FROM notes").fetchone()[0]
    if count_before and not force:
        print(f"Database already contains {count_before} notes; import skipped (use --force to reimport).")
        db.close(); return
    if force:
        # Only Obsidian imports are refreshed; memories whose file lives in the Atlas vault were made or edited here and stay.
        imported_ids=[r[0] for r in db.execute("SELECT id,source_key FROM notes WHERE source_key IS NOT NULL") if ATLAS_VAULT not in Path(r[1]).parents]
        if imported_ids:
            marks=",".join("?" for _ in imported_ids)
            db.execute(f"DELETE FROM note_search WHERE note_id IN ({marks})",imported_ids)
            db.execute(f"DELETE FROM revisions WHERE note_id IN ({marks})",imported_ids)
            db.execute(f"DELETE FROM activity WHERE note_id IN ({marks})",imported_ids)
            db.execute(f"DELETE FROM edges WHERE source_id IN ({marks}) OR target_id IN ({marks})",imported_ids+imported_ids)
            db.execute(f"DELETE FROM notes WHERE id IN ({marks})",imported_ids)
    candidates = []
    # os.walk with followlinks is required: the live memory collections are vault symlinks.
    for directory, dirs, files in os.walk(VAULT, followlinks=True):
        dirs[:] = [name for name in dirs if name != ".obsidian"]
        for name in files:
            path = Path(directory) / name
            if path.suffix.lower() in {".md", ".html", ".pdf", ".canvas", ".base"}:
                candidates.append(path)
    seen = {}
    source_to_id = {}
    for path in sorted(candidates, key=lambda p: str(p).lower()):
        try:
            raw = path.read_bytes()
            rel = str(path.relative_to(VAULT)) if VAULT in path.parents else str(path)
            key = str(path.resolve())
            title = path.stem
            if path.suffix.lower() == ".pdf":
                body = f"PDF attachment imported from {rel}. Open the attachment from this memory page."
                attachment = raw
            else:
                body = raw.decode("utf-8", errors="replace")
                attachment = None
            mime = mimetypes.guess_type(path.name)[0] or "application/octet-stream"
            base_id = "n-" + hashlib.sha1(key.encode()).hexdigest()[:14]
            # Resolving symlinks is intentional: the displayed logical location is preserved in source.
            note_id = upsert_note(db, title, body, kind_for(Path(rel)), rel, key, mime, attachment, base_id, action="import")
            source_to_id[key] = note_id
            seen[title.lower()] = note_id
        except (OSError, sqlite3.Error) as exc:
            print(f"Skipping {path}: {exc}", file=sys.stderr)
    # Turn Obsidian wiki links into navigable graph edges.
    rows = db.execute("SELECT id,body,source_key FROM notes").fetchall()
    aliases = {}
    canonical = {}
    for row in db.execute("SELECT id,title,source,source_key FROM notes"):
        aliases.setdefault(row["title"].casefold(), []).append(row["id"])
        if row["source"]: aliases.setdefault(Path(row["source"]).stem.casefold(), []).append(row["id"])
        if row["source_key"]: canonical[str(Path(row["source_key"]).resolve()).casefold()] = row["id"]
    for row in rows:
        for target in re.findall(r"\[\[([^\]|#]+)", row["body"]):
            target_name=Path(target.strip()).stem
            target_id=None
            if row["source_key"]:
                sibling=(Path(row["source_key"]).parent/(target_name+".md")).resolve()
                target_id=canonical.get(str(sibling).casefold())
            matches=set(aliases.get(target_name.casefold(),[]))
            if not target_id and len(matches)==1: target_id=next(iter(matches))
            if target_id and target_id != row["id"]:
                db.execute("INSERT OR IGNORE INTO edges(source_id,target_id,label) VALUES(?,?, 'wikilink')", (row["id"], target_id))
    db.commit()
    print(f"Imported {len(candidates)} vault items into {DB_PATH}; backup: {backup}")
    db.close()


def get_note(note_id):
    db = connect()
    sync_vault(db)
    row = db.execute("SELECT id,title,body,kind,collection,source,mime,created_at,updated_at FROM notes WHERE id=?", (note_id,)).fetchone()
    result = dict(row) if row else None
    if result:
        result["links"] = [dict(x) for x in db.execute("SELECT n.id,n.title,n.kind FROM edges e JOIN notes n ON n.id=CASE WHEN e.source_id=? THEN e.target_id ELSE e.source_id END WHERE e.source_id=? OR e.target_id=? GROUP BY n.id,n.title,n.kind", (note_id,note_id,note_id))]
        result["editable_links"] = [dict(x) for x in db.execute("SELECT n.id,n.title,n.kind FROM edges e JOIN notes n ON n.id=e.target_id WHERE e.source_id=? AND e.label='related'", (note_id,))]
        writer = db.execute("SELECT agent,session,changed_at,action FROM activity WHERE note_id=? AND action!='undo' ORDER BY id DESC LIMIT 1", (note_id,)).fetchone()
        result["written_by"] = dict(writer) if writer else None
        result["pinned"] = bool(db.execute("SELECT 1 FROM pinned WHERE note_id=?", (note_id,)).fetchone())
    db.close()
    return result


def search_notes(query="", kind="all", limit=100):
    db = connect()
    sync_vault(db)
    params = []
    where = []
    terms = [t for t in re.findall(r"[\w-]+", query, flags=re.UNICODE) if t.casefold() not in STOPWORDS] or re.findall(r"[\w-]+", query, flags=re.UNICODE)
    if terms:
        # Any term may match; bm25 ranks notes holding more of them, and a title hit counts 8x a body hit.
        match = " OR ".join('"' + t + '"*' for t in terms)
        where.append("note_search MATCH ?"); params.append(match)
    if kind and kind != "all": where.append("n.kind=?"); params.append(kind)
    sql = "SELECT n.id,n.title,n.body,n.kind,n.collection,n.source,n.created_at,n.updated_at FROM notes n"
    if terms: sql += " JOIN note_search ON note_search.note_id=n.id"
    if where: sql += " WHERE " + " AND ".join(where)
    # Best match first when searching; bodies stay out of results so a search never floods an MCP client.
    limit = min(max(int(limit),1),500)
    sql += (" ORDER BY bm25(note_search, 0, 8, 1, 0, 8)" if terms else " ORDER BY n.updated_at DESC") + " LIMIT ?"; params.append(limit)
    rows = {r["id"]: r for r in db.execute(sql, params).fetchall()}
    order = list(rows)
    meaning = semantic.semantic_rank(db, DATA_DIR, query) if terms else None
    if meaning:
        # Keyword and meaning-based results, fused: "animation rules" also finds "motion standards".
        history = {r[0] for r in db.execute("SELECT id FROM notes WHERE kind='history'")}
        order = semantic.fuse(order, meaning, limit, demote=history)
        missing = [i for i in order if i not in rows]
        if missing:
            marks = ",".join("?" * len(missing))
            for r in db.execute(f"SELECT id,title,body,kind,collection,source,created_at,updated_at FROM notes WHERE id IN ({marks})" + (" AND kind=?" if kind and kind != "all" else ""), missing + ([kind] if kind and kind != "all" else [])): rows[r["id"]] = r
        order = [i for i in order if i in rows]
    result = [{k: rows[i][k] for k in rows[i].keys() if k != "body"} | {"excerpt": excerpt(rows[i]["body"])} for i in order]
    db.close(); return result


def brief(topic, limit=10, max_chars=4000):
    """The most relevant facts about a topic, sized to fit an AI's context."""
    hits = search_notes(topic, limit=limit)
    db = connect()
    meaning = {i: text for i, _score, text in (semantic.semantic_rank(db, DATA_DIR, topic) or [])}
    db.close()
    budget = max(200, max_chars // max(1, len(hits)))
    return {"topic": topic, "facts": [{"id": h["id"], "title": h["title"], "kind": h["kind"],
             "text": re.sub(r"\s+", " ", meaning.get(h["id"]) or h["excerpt"]).strip()[:budget]} for h in hits],
            "note": "Use memory_read with an id for the full text."}


def read_capped(note, offset=0, max_chars=MAX_READ):
    if not note or not note.get("body"): return note
    body = note["body"]; offset = max(0, int(offset)); max_chars = min(max(500, int(max_chars)), 50000)
    if offset or len(body) > max_chars:
        note = dict(note, body=body[offset:offset + max_chars], total_chars=len(body), offset=offset)
        if offset + max_chars < len(body): note["truncated"] = f"Showing {offset}-{offset + max_chars} of {len(body)} chars; read again with offset={offset + max_chars}."
    return note


def trash_file(path):
    TRASH.mkdir(parents=True, exist_ok=True)
    dest, n = TRASH / path.name, 1
    while dest.exists(): dest, n = TRASH / f"{path.stem} {n}{path.suffix}", n + 1
    path.replace(dest)
    return dest


def delete_note(db, note_id, moved=()):
    row = db.execute("SELECT * FROM notes WHERE id=?", (note_id,)).fetchone()
    if not row: return
    snap = json.loads(snapshot(db, row)) | {"_was_deleted": True, "moved": list(moved), "incoming": [dict(x) for x in db.execute("SELECT source_id,label FROM edges WHERE target_id=?", (note_id,))]}
    # A memory is its Markdown file: deleting moves the file to the vault trash, and undo moves it back.
    if row["source_key"] and ATLAS_VAULT in Path(row["source_key"]).parents and Path(row["source_key"]).is_file():
        snap |= {"file": row["source_key"], "trashed": str(trash_file(Path(row["source_key"])))}
    db.execute("INSERT INTO revisions(note_id,snapshot,changed_at,action) VALUES(?,?,?, 'delete')", (note_id, json.dumps(snap, ensure_ascii=False), now()))
    db.execute("INSERT INTO activity(note_id,changed_at,action,agent,session) VALUES(?,?, 'delete',?,?)", (note_id, now(), AGENT["name"], AGENT["session"]))
    db.execute("DELETE FROM note_search WHERE note_id=?", (note_id,))
    db.execute("DELETE FROM notes WHERE id=?", (note_id,))


def delete(note_id):
    db = connect(); sync_vault(db)
    if not db.execute("SELECT 1 FROM notes WHERE id=?", (note_id,)).fetchone(): db.close(); raise ValueError("memory not found")
    delete_note(db, note_id); db.commit(); db.close()
    return {"ok": True, "id": note_id}


def trash():
    """Deleted memories that can still be put back, newest first."""
    db = connect(); seen, out = set(), []
    for row in db.execute("SELECT r.note_id,r.snapshot,r.changed_at FROM revisions r LEFT JOIN notes n ON n.id=r.note_id WHERE r.action='delete' AND n.id IS NULL ORDER BY r.id DESC"):
        if row["note_id"] in seen: continue
        seen.add(row["note_id"]); snap = json.loads(row["snapshot"])
        out.append({"id": row["note_id"], "title": snap["title"], "kind": snap["kind"], "deleted_at": row["changed_at"], "excerpt": excerpt(snap["body"])})
    db.close(); return out


def health_action(data):
    action = data.get("action"); db = connect()
    if action == "dismiss":
        read_state(db); db.execute("INSERT OR IGNORE INTO dismissed(key) VALUES(?)", (data["key"],)); write_state(db); db.commit(); db.close(); return {"ok": True}
    if action == "link":
        a = get_note(data["source"]); db.close()
        if not a: raise ValueError("memory not found")
        if not data.get("targets"): raise ValueError("pick at least one memory to link")
        return save_note({"id": a["id"], "title": a["title"], "body": a["body"], "kind": a["kind"], "links": [x["id"] for x in a["editable_links"]] + data["targets"]})
    if action == "repath":
        note = get_note(data["id"]); db.close()
        if not note or data["old"] not in note["body"]: raise ValueError("that path is no longer in the memory")
        return update_body(note, note["body"].replace(data["old"], data["new"]))
    if action == "merge":
        keep, drop = get_note(data["keep"]), get_note(data["drop"])
        if not keep or not drop: db.close(); raise ValueError("memory not found")
        db.close()
        # Save the merged text first so undo restores the kept memory's own links, then delete the duplicate.
        merged = save_note({"id": keep["id"], "title": keep["title"], "kind": keep["kind"], "body": keep["body"].rstrip() + f"\n\n## Merged from {drop['title']}\n\n" + semantic.FRONT.sub("", drop["body"]).strip()})
        db = connect(); moved = []
        for e in db.execute("SELECT source_id,target_id,label FROM edges WHERE source_id=? OR target_id=?", (drop["id"], drop["id"])).fetchall():
            src, dst = (keep["id"], e["target_id"]) if e["source_id"] == drop["id"] else (e["source_id"], keep["id"])
            if src != dst and db.execute("INSERT OR IGNORE INTO edges(source_id,target_id,label) VALUES(?,?,?)", (src, dst, e["label"])).rowcount: moved.append([src, dst, e["label"]])
        delete_note(db, drop["id"], moved); db.commit(); db.close()
        return get_note(keep["id"])
    if action == "split":
        note = get_note(data["id"]); db.close()
        parts = semantic.sections(note["title"], note["body"]); at = int(data["at"])
        front = semantic.FRONT.match(note["body"]); head = front.group(0) if front else ""
        left = head + "\n\n".join(t for _h, t in parts[:at]); right = "\n\n".join(t for _h, t in parts[at:])
        new = save_note({"title": data.get("title") or parts[at][0], "kind": note["kind"], "body": right, "links": [note["id"]]})
        save_note({"id": note["id"], "title": note["title"], "kind": note["kind"], "body": left,
                   "links": [x["id"] for x in note["editable_links"]] + [new["id"]]})
        return new
    db.close(); raise ValueError("unknown health action")


def excerpt(body):
    front = re.match(r"---\s*\n([\s\S]*?)\n---\s*\n?", body)
    desc = re.search(r"^description:\s*[\"']?(.+?)[\"']?\s*$", front.group(1), re.M) if front else None
    text = desc.group(1) if desc else body[front.end():] if front else body
    return re.sub(r"\s+", " ", re.sub(r"[#*`>|]+", " ", text)).strip()[:220]


def vault_kind(kind):
    return {"memory":"Memories", "personal":"Personal", "rule":"Rules", "playbook":"Playbooks",
            "history":"History", "document":"Documents", "note":"Notes"}.get(kind, "Notes")


def vault_note_path(note_id, title, kind):
    return ATLAS_VAULT / vault_kind(kind) / f"{slug(title)}-{note_id[-6:]}.md"


def render_vault_note(note, links=(), note_path=None):
    note = dict(note)
    metadata = {"id": note["id"], "title": note["title"], "kind": note["kind"], "by": AGENT["name"]}
    if note.get("collection"): metadata["collection"] = note["collection"]
    encoded = base64.urlsafe_b64encode(json.dumps(metadata, ensure_ascii=False).encode()).decode().rstrip("=")
    body = note["body"] or ""
    attachment_block = ""
    if note.get("attachment"):
        extension = mimetypes.guess_extension(note["mime"] or "application/octet-stream") or ".bin"
        attachment_name = f"{note['id']}{extension}"
        attachment_dir = ATLAS_VAULT / "Attachments"
        attachment_dir.mkdir(parents=True, exist_ok=True)
        (attachment_dir / attachment_name).write_bytes(note["attachment"])
        attachment_block = f"\n\n<!-- memory-atlas-attachment:start -->\n[Open attachment](../Attachments/{attachment_name})\n<!-- memory-atlas-attachment:end -->"
    meta_line = f"<!-- memory-atlas:{encoded} -->"
    frontmatter = re.match(r"\A---\s*\n[\s\S]*?\n---\s*\n?", body)
    if frontmatter:
        body = body[:frontmatter.end()] + meta_line + "\n" + body[frontmatter.end():]
    else:
        body = meta_line + "\n" + body
    block = "\n\n<!-- memory-atlas-links:start -->\n"
    for link in links:
        target = vault_note_path(link["id"], link["title"], link["kind"]).with_suffix("")
        relative = os.path.relpath(target, start=note_path.parent).replace(os.sep, "/") if note_path else target.as_posix()
        block += f"- [[{relative}|{link['title']}]]\n"
    block += "<!-- memory-atlas-links:end -->"
    return f"{body.rstrip()}{attachment_block}{block}\n"


def write_vault_note(note, links=(), old_path=None):
    path = vault_note_path(note["id"], note["title"], note["kind"])
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(".md.tmp")
    temporary.write_text(render_vault_note(note, links, path), encoding="utf-8")
    temporary.replace(path)
    if old_path and Path(old_path) != path:
        prior = Path(old_path)
        if prior.is_file() and ATLAS_VAULT in prior.parents:
            prior.unlink()
    return path


def export_vault():
    """Materialize every indexed memory as an Obsidian-readable Markdown file."""
    db = connect()
    rows = db.execute("SELECT * FROM notes ORDER BY kind,title").fetchall()
    for row in rows:
        links = db.execute("SELECT n.id,n.title,n.kind FROM edges e JOIN notes n ON n.id=e.target_id WHERE e.source_id=? AND e.label='related' ORDER BY n.title", (row["id"],)).fetchall()
        old_path = row["source_key"]
        path = write_vault_note(row, links, old_path)
        db.execute("UPDATE notes SET source_key=?,mime=CASE WHEN attachment IS NULL THEN 'text/markdown' ELSE mime END WHERE id=?", (str(path), row["id"]))
    db.commit()
    db.close()
    print(f"Exported {len(rows)} Markdown notes to {ATLAS_VAULT}")


def parse_vault_note(path):
    text = path.read_text(encoding="utf-8", errors="replace")
    meta = {}
    marker = re.search(r"(?m)^<!-- memory-atlas:([A-Za-z0-9_=-]+) -->\n?", text)
    if marker:
        token = marker.group(1)
        try:
            token += "=" * (-len(token) % 4)
            meta = json.loads(base64.urlsafe_b64decode(token).decode())
            text = text[:marker.start()] + text[marker.end():]
        except (ValueError, UnicodeError, json.JSONDecodeError): pass
    text = re.sub(r"\n?<!-- memory-atlas-attachment:start -->[\s\S]*?<!-- memory-atlas-attachment:end -->", "", text)
    related = []
    links_match = re.search(r"\n?<!-- memory-atlas-links:start -->\n([\s\S]*?)<!-- memory-atlas-links:end -->\s*$", text)
    if links_match:
        related = re.findall(r"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]", links_match.group(1))
        text = text[:links_match.start()].rstrip()
    kind = meta.get("kind") or {"memories":"memory", "personal":"personal", "rules":"rule", "playbooks":"playbook", "history":"history", "documents":"document", "notes":"note"}.get(path.parent.name.casefold(), "note")
    title = meta.get("title") or re.sub(r"-[0-9a-f]{6}$", "", path.stem).replace("-", " ").strip().title()
    note_id = meta.get("id") or "n-" + hashlib.sha1(str(path.resolve()).encode()).hexdigest()[:14]
    return {"id":note_id, "title":title, "body":text, "kind":kind, "collection":meta.get("collection") or None, "related":related, "marked":bool(meta)}


def mark_collection(path, collection):
    """Set the collection in a file's id marker and leave the rest of the file exactly as it is."""
    text = path.read_text(encoding="utf-8")
    marker = re.search(r"(?m)^<!-- memory-atlas:([A-Za-z0-9_=-]+) -->", text)
    token = marker.group(1)
    meta = json.loads(base64.urlsafe_b64decode(token + "=" * (-len(token) % 4)).decode()) | {"collection": collection}
    encoded = base64.urlsafe_b64encode(json.dumps(meta, ensure_ascii=False).encode()).decode().rstrip("=")
    temporary = path.with_suffix(".md.tmp")
    temporary.write_text(text[:marker.start(1)] + encoded + text[marker.end(1):], encoding="utf-8")
    temporary.replace(path)


def sync_vault(db):
    """Refresh the SQLite search/index from Markdown edits and new vault files."""
    if not ATLAS_VAULT.is_dir():
        return
    try: files = sorted(p for p in ATLAS_VAULT.rglob("*.md") if not {"Attachments", ".trash"} & set(p.relative_to(ATLAS_VAULT).parts))
    except PermissionError: return
    # iCloud keeps both sides of a clash as "note.md" and "note 2.md" with the same id; the newest one wins.
    notes = []
    for path in files:
        try: notes.append((path, parse_vault_note(path), path.stat().st_mtime))
        except OSError: continue
    newest = {}
    for path, note, mtime in notes:
        if note["id"] not in newest or mtime > newest[note["id"]][2]: newest[note["id"]] = (path, note, mtime)
    parsed = []
    for path, note, _mtime in sorted(newest.values(), key=lambda x: str(x[0])):
        try:
            old = db.execute("SELECT * FROM notes WHERE id=?", (note["id"],)).fetchone()
            if old:
                if old["title"] != note["title"] or old["body"].rstrip() != note["body"].rstrip() or old["kind"] != note["kind"] or old["collection"] != note["collection"]:
                    upsert_note(db, note["title"], note["body"], note["kind"], source="Atlas Vault", note_id=note["id"], action="external edit", collection=note["collection"])
                db.execute("UPDATE notes SET source_key=?,mime=CASE WHEN attachment IS NULL THEN 'text/markdown' ELSE mime END WHERE id=?", (str(path), note["id"]))
            else:
                # A personal note the phone couldn't sort gets a second try here, where the meaning index lives.
                found = sort_note(db, note["title"], note["body"]) if note["kind"] == "personal" and not note["collection"] else None
                upsert_note(db, note["title"], note["body"], note["kind"], source="Atlas Vault", source_key=str(path), mime="text/markdown", note_id=note["id"], action="import", collection=found or note["collection"])
                if not note["marked"]:
                    row = db.execute("SELECT * FROM notes WHERE id=?", (note["id"],)).fetchone()
                    write_vault_note(row, (), path)
                elif found: mark_collection(path, found)
            parsed.append((path, note))
        except (OSError, sqlite3.Error):
            continue

    by_title = {}
    for row in db.execute("SELECT id,title FROM notes"):
        by_title.setdefault(row["title"].casefold(), set()).add(row["id"])
    by_path = {str(path.with_suffix("").resolve()).casefold(): note["id"] for path, note in parsed}
    folder = {note["id"]: path.parent for path, note in parsed}
    for path, note in parsed:
        db.execute("DELETE FROM edges WHERE source_id=?", (note["id"],))
        targets = [(m[1], "wikilink") for m in re.finditer(r"\[\[([^\]|#]+)(?:\|[^\]]*)?\]\]", note["body"])]
        targets += [(target, "related") for target, _alias in note["related"]]
        for target, label in targets:
            target = target.strip()
            candidate = target if target.endswith(".md") else target + ".md"
            resolved = (path.parent / candidate).resolve()
            target_id = by_path.get(str(resolved.with_suffix("")).casefold())
            if not target_id:
                basename = Path(target.split("/")[-1]).stem
                matches = by_title.get(basename.casefold(), set())
                # A title shared by a memory and its history log resolves to the one in the same folder, as the import did.
                if len(matches) > 1: matches = {m for m in matches if folder.get(m) == path.parent} or matches
                if len(matches) == 1: target_id = next(iter(matches))
            if target_id and target_id != note["id"]:
                db.execute("INSERT OR IGNORE INTO edges(source_id,target_id,label) VALUES(?,?,?)", (note["id"], target_id, label))
    # A Markdown file deleted from the Atlas vault deletes its memory (undoable). A file that was only renamed
    # still carries the note's id in its front matter, so it is found above and is not treated as gone.
    live = {note["id"] for _path, note in parsed}
    # A vault folder with nothing in it at all is unreachable (not synced yet, no permission), not emptied on purpose.
    if not live and not any(ATLAS_VAULT.iterdir()): db.commit(); return
    for row in db.execute("SELECT id,source_key FROM notes WHERE source_key LIKE '%.md'").fetchall():
        key = Path(row["source_key"])
        if ATLAS_VAULT in key.parents and "Attachments" not in key.parts and row["id"] not in live and not key.exists():
            delete_note(db, row["id"])
    read_state(db)
    db.commit()


def read_state(db):
    """The vault's state file is the truth for pins and dismissals (the phone writes it too); the tables mirror it."""
    try: state = json.loads(STATE.read_text(encoding="utf-8"))
    except FileNotFoundError: return write_state(db)
    except (OSError, ValueError): return
    ids = {r[0] for r in db.execute("SELECT id FROM notes")}
    db.execute("DELETE FROM pinned"); db.executemany("INSERT INTO pinned(note_id) VALUES(?)", [(i,) for i in set(state.get("pinned", [])) & ids])
    db.execute("DELETE FROM dismissed"); db.executemany("INSERT INTO dismissed(key) VALUES(?)", [(k,) for k in set(state.get("dismissed", []))])


def write_state(db):
    state = {"pinned": sorted(r[0] for r in db.execute("SELECT note_id FROM pinned")), "dismissed": sorted(r[0] for r in db.execute("SELECT key FROM dismissed"))}
    STATE.parent.mkdir(parents=True, exist_ok=True)
    temporary = STATE.with_suffix(".tmp"); temporary.write_text(json.dumps(state, indent=1), encoding="utf-8"); temporary.replace(STATE)


def save_note(args):
    title = str(args.get("title", "")).strip()
    body = str(args.get("body", ""))
    if not title: raise ValueError("title is required")
    kind = str(args.get("kind", "memory"))
    if kind not in {"memory","history","rule","playbook","personal","document","note"}: raise ValueError("unknown memory type")
    db = connect()
    sync_vault(db)
    note_id = args.get("id")
    if note_id and not db.execute("SELECT 1 FROM notes WHERE id=?", (note_id,)).fetchone(): raise ValueError("memory not found")
    previous = db.execute("SELECT source_key,collection FROM notes WHERE id=?", (note_id,)).fetchone() if note_id else None
    old_path = previous["source_key"] if previous else None
    # Given wins ("" means Unsorted); an edit keeps where the note is; a new personal note sorts itself.
    if "collection" in args: collection = str(args["collection"] or "").strip() or None
    elif previous: collection = previous["collection"]
    else: collection = sort_note(db, title, body) if kind == "personal" else None
    group = group_title(title, unsorted(db)) if kind == "personal" and not previous and not collection and "collection" not in args else None
    if group: collection = group[0]
    note_id = upsert_note(db,title,body,kind,source="Memory Atlas",note_id=note_id,action="update" if note_id else "create",collection=collection)
    for other in group[1] if group else (): move_note(db, other, collection)
    if "links" in args:
        db.execute("DELETE FROM edges WHERE source_id=? AND label='related'",(note_id,))
    elif previous is None and kind not in {"history","document"} and len(body) >= 120:
        # A new memory with no links chosen: connect it to its closest matches so it doesn't start as an orphan.
        args = args | {"links": semantic.neighbours(db, DATA_DIR, note_id)}
    for target in args.get("links", []):
        target_id = target if db.execute("SELECT 1 FROM notes WHERE id=?", (target,)).fetchone() else None
        if not target_id:
            row = db.execute("SELECT id FROM notes WHERE title=? COLLATE NOCASE", (str(target),)).fetchone()
            target_id = row["id"] if row else None
        if target_id and target_id != note_id: db.execute("INSERT OR IGNORE INTO edges(source_id,target_id,label) VALUES(?,?, 'related')", (note_id,target_id))
    write_note_file(db, note_id, old_path)
    db.commit(); db.close(); return get_note(note_id)


def write_note_file(db, note_id, old_path):
    saved = db.execute("SELECT * FROM notes WHERE id=?", (note_id,)).fetchone()
    links = db.execute("SELECT n.id,n.title,n.kind FROM edges e JOIN notes n ON n.id=e.target_id WHERE e.source_id=? AND e.label='related' ORDER BY n.title", (note_id,)).fetchall()
    path = write_vault_note(saved, links, old_path)
    db.execute("UPDATE notes SET source_key=?,mime=CASE WHEN attachment IS NULL THEN 'text/markdown' ELSE mime END WHERE id=?", (str(path), note_id))


def unsorted(db, skip=None):
    return [(r["id"], r["title"]) for r in db.execute("SELECT id,title FROM notes WHERE kind='personal' AND (collection IS NULL OR collection='') AND id!=? ORDER BY created_at", (skip or "",))]


def move_note(db, note_id, collection):
    """Put a note in a collection, keeping its text and links (undoable, like any change)."""
    row = db.execute("SELECT * FROM notes WHERE id=?", (note_id,)).fetchone()
    upsert_note(db, row["title"], row["body"], row["kind"], note_id=note_id, action="sort", collection=collection)
    write_note_file(db, note_id, row["source_key"])


def sort_unsorted():
    """Sort every Unsorted personal note by the same rules a new note gets; ones that still fit nowhere stay."""
    db = connect(); sync_vault(db); moved = 0
    for note_id, title in unsorted(db):
        if db.execute("SELECT collection FROM notes WHERE id=?", (note_id,)).fetchone()["collection"]: continue  # grouped already
        body = db.execute("SELECT body FROM notes WHERE id=?", (note_id,)).fetchone()["body"]
        found = sort_note(db, title, body, note_id)
        group = (found, [note_id]) if found else group_title(title, unsorted(db, note_id))
        if group and not found: group = (group[0], [note_id] + group[1])
        for i in group[1] if group else (): move_note(db, i, group[0]); moved += 1
    db.commit(); db.close(); return {"sorted": moved}


def update_body(note, body):
    """Save a new body for an existing memory, keeping its title, type and links."""
    return save_note({"id": note["id"], "title": note["title"], "kind": note["kind"], "body": body})


TASK = re.compile(r"^(\s*[-*+] \[)([ xX])(\]\s?.*)$")
DUE = re.compile(r"\s*\bdue:(\d{4}-\d{2}-\d{2})\b")


def toggle_task(note_id, line):
    note = get_note(note_id)
    if not note: raise ValueError("memory not found")
    lines = note["body"].replace("\r", "").split("\n")
    m = TASK.match(lines[line]) if 0 <= line < len(lines) else None
    if not m: raise ValueError("that line is no longer a task")
    lines[line] = m[1] + (" " if m[2].strip() else "x") + m[3]
    return update_body(note, "\n".join(lines))


def today_tasks():
    """Open tasks that are overdue, due within a week, or marked top priority with a leading !."""
    db = connect(); sync_vault(db)
    rows = db.execute("SELECT id,title,body FROM notes WHERE kind NOT IN ('history','document')").fetchall(); db.close()
    today, out = date.today(), []
    for r in rows:
        for i, l in enumerate(r["body"].replace("\r", "").split("\n")):
            m = TASK.match(l)
            if not m or m[2].strip(): continue
            text = m[3][1:].strip(); due = DUE.search(text); top = text.startswith("!")
            try: d = date.fromisoformat(due[1]) if due else None
            except ValueError: d = None
            group = ("overdue" if d < today else "today" if d == today else "week" if d <= today + timedelta(days=7) else None) if d else None
            group = group or ("top" if top else None)
            if group: out.append({"id": r["id"], "title": r["title"], "line": i, "text": DUE.sub("", text).lstrip("! ").strip(), "due": d.isoformat() if d else None, "group": group})
    order = {"overdue": 0, "today": 1, "week": 2, "top": 3}
    return sorted(out, key=lambda x: (order[x["group"]], x["due"] or "", x["title"]))


def daily(day=None):
    title = day or date.today().isoformat()
    db = connect(); sync_vault(db)
    row = db.execute("SELECT id FROM notes WHERE title=? AND kind='note'", (title,)).fetchone(); db.close()
    return get_note(row["id"]) if row else save_note({"title": title, "kind": "note", "body": f"# {title}\n"})


def day_activity(day):
    """What changed and what the assistants read on one local day, newest first. Computed, never stored."""
    d = date.fromisoformat(day)
    start, end = (datetime.combine(x, dtime.min).astimezone().astimezone(timezone.utc).isoformat(timespec="seconds") for x in (d, d + timedelta(days=1)))
    db = connect()
    rows = [dict(x) for x in db.execute("""SELECT a.changed_at at,a.agent,a.action,a.note_id,n.title FROM activity a LEFT JOIN notes n ON n.id=a.note_id WHERE a.changed_at>=? AND a.changed_at<?
        UNION ALL SELECT a.at,a.agent,a.action,a.note_id,n.title FROM access a LEFT JOIN notes n ON n.id=a.note_id WHERE a.at>=? AND a.at<? ORDER BY 1 DESC LIMIT 150""", (start, end, start, end))]
    db.close(); return rows


def capture(text):
    """A new personal note: the first line is its title, the rest its text. It sorts itself into a collection."""
    title, _nl, body = str(text).strip().partition("\n")
    if not title.strip(): raise ValueError("nothing to save")
    return save_note({"title": title.strip()[:180], "kind": "personal", "body": body.strip() + "\n" if body.strip() else ""})


def toggle_pin(note_id):
    db = connect()
    if not db.execute("SELECT 1 FROM notes WHERE id=?", (note_id,)).fetchone(): db.close(); raise ValueError("memory not found")
    read_state(db)
    gone = db.execute("DELETE FROM pinned WHERE note_id=?", (note_id,)).rowcount
    if not gone: db.execute("INSERT INTO pinned(note_id) VALUES(?)", (note_id,))
    write_state(db); db.commit(); db.close(); return {"pinned": not gone}


def undo_last(note_id=None):
    db=connect()
    sync_vault(db)
    row = db.execute("SELECT * FROM revisions" + (" WHERE note_id=?" if note_id else "") + " ORDER BY id DESC LIMIT 1", ((note_id,) if note_id else ())).fetchone()
    if not row: db.close(); return {"ok":False,"message":"No change to undo"}
    old=json.loads(row["snapshot"])
    current=db.execute("SELECT * FROM notes WHERE id=?",(row["note_id"],)).fetchone()
    if not current and old.get("_was_deleted"):
        stamp = now()
        db.execute("INSERT INTO notes(id,title,body,kind,collection,source,created_at,updated_at) VALUES(?,?,?,?,?, 'Memory Atlas',?,?)", (row["note_id"], old["title"], old["body"], old["kind"], old.get("collection"), stamp, stamp))
        index_note(db, row["note_id"], old["title"], old["body"], old["kind"], old.get("collection"))
        for e in old.get("edges", []): db.execute("INSERT OR IGNORE INTO edges(source_id,target_id,label) SELECT ?,?,? WHERE EXISTS(SELECT 1 FROM notes WHERE id=?)", (row["note_id"], e["target_id"], e["label"], e["target_id"]))
        for src, dst, label in old.get("moved", []): db.execute("DELETE FROM edges WHERE source_id=? AND target_id=? AND label=?", (src, dst, label))
        for e in old.get("incoming", []): db.execute("INSERT OR IGNORE INTO edges(source_id,target_id,label) SELECT ?,?,? WHERE EXISTS(SELECT 1 FROM notes WHERE id=?)", (e["source_id"], row["note_id"], e["label"], e["source_id"]))
        restored = db.execute("SELECT * FROM notes WHERE id=?", (row["note_id"],)).fetchone()
        trashed, home = Path(old.get("trashed") or "/nonexistent"), Path(old.get("file") or "/nonexistent")
        if trashed.is_file() and not home.exists():
            home.parent.mkdir(parents=True, exist_ok=True); trashed.replace(home); path = home
        else: path = write_vault_note(restored, [], None)
        db.execute("UPDATE notes SET source_key=?,mime=CASE WHEN attachment IS NULL THEN 'text/markdown' ELSE mime END WHERE id=?", (str(path), row["note_id"]))
        db.execute("DELETE FROM revisions WHERE id=?", (row["id"],))
        db.execute("INSERT INTO activity(note_id,changed_at,action,agent,session) VALUES(?,?, 'undo',?,?)", (row["note_id"], stamp, AGENT["name"], AGENT["session"]))
        db.commit(); db.close(); return get_note(row["note_id"])
    if current:
        if old.get("_deleted"):
            managed = current["source_key"] and ATLAS_VAULT in Path(current["source_key"]).parents
            if managed and Path(current["source_key"]).is_file(): Path(current["source_key"]).unlink()
            if current["attachment"]:
                extension = mimetypes.guess_extension(current["mime"] or "application/octet-stream") or ".bin"
                attachment = ATLAS_VAULT / "Attachments" / f"{row['note_id']}{extension}"
                if attachment.is_file(): attachment.unlink()
            db.execute("DELETE FROM note_search WHERE note_id=?",(row["note_id"],))
            db.execute("DELETE FROM notes WHERE id=?",(row["note_id"],))
            db.execute("DELETE FROM revisions WHERE id=?",(row["id"],))
            db.execute("INSERT INTO activity(note_id,changed_at,action,agent,session) VALUES(?,?, 'undo',?,?)",(row["note_id"],now(),AGENT["name"],AGENT["session"]))
            db.commit(); db.close(); return {"ok":True,"removed":row["note_id"]}
        db.execute("UPDATE notes SET title=?,body=?,kind=?,collection=?,updated_at=? WHERE id=?",(old["title"],old["body"],old["kind"],old.get("collection"),now(),row["note_id"]))
        db.execute("DELETE FROM edges WHERE source_id=?",(row["note_id"],))
        for edge in old.get("edges",[]):
            if db.execute("SELECT 1 FROM notes WHERE id=?",(edge["target_id"],)).fetchone():
                db.execute("INSERT OR IGNORE INTO edges(source_id,target_id,label) VALUES(?,?,?)",(row["note_id"],edge["target_id"],edge["label"]))
        index_note(db, row["note_id"], old["title"], old["body"], old["kind"], old.get("collection"))
        restored = db.execute("SELECT * FROM notes WHERE id=?", (row["note_id"],)).fetchone()
        links = db.execute("SELECT n.id,n.title,n.kind FROM edges e JOIN notes n ON n.id=e.target_id WHERE e.source_id=? AND e.label='related' ORDER BY n.title", (row["note_id"],)).fetchall()
        path = write_vault_note(restored, links, restored["source_key"])
        db.execute("UPDATE notes SET source_key=?,mime=CASE WHEN attachment IS NULL THEN 'text/markdown' ELSE mime END WHERE id=?", (str(path), row["note_id"]))
        db.execute("DELETE FROM revisions WHERE id=?",(row["id"],))
        db.execute("INSERT INTO activity(note_id,changed_at,action,agent,session) VALUES(?,?, 'undo',?,?)",(row["note_id"],now(),AGENT["name"],AGENT["session"]))
        db.commit()
    result=get_note(row["note_id"]); db.close(); return result or {"ok":False}


def graph_data(kind="all", query=""):
    db=connect(); params=[]; where=[]
    sync_vault(db)
    if kind!="all": where.append("kind=?"); params.append(kind)
    terms=re.findall(r"[\w-]+",query,flags=re.UNICODE)
    if terms:
        where.append("id IN (SELECT note_id FROM note_search WHERE note_search MATCH ?)")
        params.append(" AND ".join('"'+t+'"*' for t in terms))
    sql="SELECT id,title,kind,collection FROM notes"+(" WHERE "+" AND ".join(where) if where else "")
    nodes=[dict(r) for r in db.execute(sql,params)]
    ids={n["id"] for n in nodes}
    edges=[dict(r) for r in db.execute("SELECT source_id,target_id,label FROM edges") if r["source_id"] in ids and r["target_id"] in ids]
    db.close(); return {"nodes":nodes,"edges":edges}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def send_json(self, obj, status=200):
        data=json.dumps(obj,ensure_ascii=False).encode()
        self.send_response(status); self.send_header("Content-Type","application/json; charset=utf-8"); self.send_header("Content-Length",str(len(data))); self.send_header("Cache-Control","no-store"); self.end_headers(); self.wfile.write(data)
    def trusted(self, post=False):
        """Refuse other websites: a wrong Host means DNS rebinding, a foreign Origin means a cross-site request.
        Requiring JSON on writes makes any cross-origin POST need a CORS preflight, which this server never grants."""
        host_ok = self.headers.get("Host","") in {f"127.0.0.1:{self.server.server_port}", f"localhost:{self.server.server_port}"}
        origin = self.headers.get("Origin")
        origin_ok = origin is None or origin in {f"http://{self.headers.get('Host')}"}
        json_ok = not post or self.headers.get("Content-Type","").split(";")[0].strip() == "application/json"
        if host_ok and origin_ok and json_ok: return True
        self.send_json({"error":"forbidden"},403); return False
    def do_GET(self):
        if not self.trusted(): return
        p=urlparse(self.path); path=unquote(p.path)
        if path=="/": return self.serve(ROOT/"static"/"index.html","text/html; charset=utf-8")
        if path.startswith("/static/"):
            target=(ROOT/"static"/path.removeprefix("/static/")).resolve()
            if ROOT.joinpath("static").resolve() not in target.parents: return self.send_error(404)
            return self.serve(target,mimetypes.guess_type(target.name)[0] or "application/octet-stream")
        if path=="/api/notes":
            q=__import__("urllib.parse",fromlist=["parse_qs"]).parse_qs(p.query)
            return self.send_json(search_notes(q.get("q",[""])[0],q.get("kind",["all"])[0],q.get("limit",["100"])[0]))
        if path=="/api/graph":
            q=__import__("urllib.parse",fromlist=["parse_qs"]).parse_qs(p.query)
            return self.send_json(graph_data(q.get("kind",["all"])[0],q.get("q",[""])[0]))
        if path.startswith("/api/notes/"): return self.send_json(get_note(path.rsplit("/",1)[-1]) or {}, 200)
        if path.startswith("/api/attachment/"):
            db=connect(); row=db.execute("SELECT mime,attachment FROM notes WHERE id=?",(path.rsplit("/",1)[-1],)).fetchone(); db.close()
            if not row or not row["attachment"]: return self.send_error(404)
            b=row["attachment"]; self.send_response(200); self.send_header("Content-Type",row["mime"]); self.send_header("Content-Length",str(len(b))); self.send_header("Content-Disposition","inline"); self.end_headers(); self.wfile.write(b); return
        if path=="/api/stats":
            db=connect(); sync_vault(db); items={r["kind"]:r["n"] for r in db.execute("SELECT kind,count(*) n FROM notes GROUP BY kind")}; total=db.execute("SELECT count(*) FROM notes").fetchone()[0]; edges=db.execute("SELECT count(*) FROM edges").fetchone()[0]; changed=db.execute("SELECT count(*) FROM revisions").fetchone()[0]; db.close()
            return self.send_json({"total":total,"edges":edges,"revisions":changed,"kinds":items})
        if path=="/api/revisions":
            db=connect(); sync_vault(db); rows=[dict(x) for x in db.execute("SELECT a.id,a.note_id,n.title,a.changed_at,a.action,a.agent,a.session FROM activity a LEFT JOIN notes n ON n.id=a.note_id ORDER BY a.id DESC LIMIT 40")]; db.close(); return self.send_json(rows)
        if path=="/api/ai":
            q=__import__("urllib.parse",fromlist=["parse_qs"]).parse_qs(p.query); after=int(q.get("after",["0"])[0] or 0)
            db=connect(); sql="SELECT a.id,a.note_id,n.title,n.kind,a.at,a.agent,a.session,a.action FROM access a LEFT JOIN notes n ON n.id=a.note_id"
            rows=[dict(x) for x in db.execute(sql+" WHERE a.id>? ORDER BY a.id LIMIT 200",(after,))] if after else [dict(x) for x in db.execute(sql+" ORDER BY a.id DESC LIMIT 12")][::-1]
            db.close(); return self.send_json(rows)
        if path=="/api/trash": return self.send_json(trash())
        if path=="/api/today": return self.send_json(today_tasks())
        if path.startswith("/api/day/"):
            try: return self.send_json(day_activity(path.rsplit("/",1)[-1]))
            except ValueError as exc: return self.send_json({"error":str(exc)},400)
        if path=="/api/pins":
            db=connect(); read_state(db); db.commit(); rows=[dict(x) for x in db.execute("SELECT n.id,n.title,n.kind FROM pinned p JOIN notes n ON n.id=p.note_id ORDER BY n.title COLLATE NOCASE")]; db.close(); return self.send_json(rows)
        if path=="/api/health":
            db=connect(); sync_vault(db); dismissed={r[0] for r in db.execute("SELECT key FROM dismissed")}; issues=semantic.health(db,DATA_DIR,dismissed); db.close()
            return self.send_json(issues)
        return self.send_error(404)
    def do_POST(self):
        if not self.trusted(post=True): return
        try:
            data=json.loads(self.rfile.read(int(self.headers.get("Content-Length",0))) or b"{}")
            if self.path=="/api/notes": return self.send_json(save_note(data))
            if self.path=="/api/undo": return self.send_json(undo_last(data.get("id")))
            if self.path=="/api/health": return self.send_json(health_action(data))
            if self.path=="/api/toggle": return self.send_json(toggle_task(data["id"], int(data["line"])))
            if self.path=="/api/capture": return self.send_json(capture(data.get("text","")))
            if self.path=="/api/sort": return self.send_json(sort_unsorted())
            if self.path=="/api/daily": return self.send_json(daily())
            if self.path=="/api/pin": return self.send_json(toggle_pin(data["id"]))
            if self.path=="/api/delete": return self.send_json(delete(data["id"]))
            if self.path=="/api/tool": return self.send_json(run_tool(data["tool"], data.get("args", {}), data.get("agent"), data.get("session")))
            self.send_error(404)
        except (ValueError,KeyError,sqlite3.Error) as exc: self.send_json({"error":str(exc)},400)
    def serve(self,path,mime):
        try: data=path.read_bytes()
        except OSError: return self.send_error(404)
        self.send_response(200); self.send_header("Content-Type",mime); self.send_header("Content-Length",str(len(data))); self.end_headers(); self.wfile.write(data)


def adopt_vault():
    """A second line "from <old vault>" in vault-path asks the app to move in: copy every file the new vault lacks
    or has an older copy of, then keep the old folder as a backup. The app does it because only it may use iCloud."""
    lines = VAULT_SETTING.read_text().splitlines() if VAULT_SETTING.is_file() else []
    if len(lines) < 2 or not lines[1].startswith("from "): return
    old = Path(lines[1][5:].strip()).expanduser()
    if old.is_dir():
        copied = 0
        for src in old.rglob("*"):
            if not src.is_file() or src.name == ".DS_Store": continue
            dst = ATLAS_VAULT / src.relative_to(old)
            if dst.exists() and dst.stat().st_mtime >= src.stat().st_mtime: continue
            dst.parent.mkdir(parents=True, exist_ok=True); shutil.copy2(src, dst); copied += 1
        old.rename(old.with_name(old.name + " (before iCloud)"))
        print(f"Moved into {ATLAS_VAULT}: {copied} files copied; the old vault is kept as '{old.name} (before iCloud)'.", flush=True)
    VAULT_SETTING.write_text(lines[0] + "\n")


def serve(host="127.0.0.1",port=8764):
    adopt_vault()
    connect().close()
    server=ThreadingHTTPServer((host,port),Handler)
    print(f"Memory Atlas running at http://{host}:{port}",flush=True)
    server.serve_forever()


TOOLS=[
 {"name":"memory_search","description":"Search the shared Memory Atlas by words and meaning; returns titles and short excerpts, best match first. Use before making decisions that might depend on remembered preferences or project context.","inputSchema":{"type":"object","properties":{"query":{"type":"string"},"kind":{"type":"string","description":"Optional type filter: memory, history, rule, playbook, personal, document, note"},"limit":{"type":"integer","description":"Max results, default 15"}},"required":["query"]}},
 {"name":"memory_brief","description":"Get the most relevant remembered facts about a project or topic in one compact answer (default 10 facts, about 4000 characters). Start here when picking up work on a project.","inputSchema":{"type":"object","properties":{"topic":{"type":"string"},"limit":{"type":"integer"},"max_chars":{"type":"integer"}},"required":["topic"]}},
 {"name":"memory_read","description":"Read one memory by its id or exact title. Long memories come back in pages of max_chars (default 12000); use offset to continue.","inputSchema":{"type":"object","properties":{"id":{"type":"string"},"title":{"type":"string"},"offset":{"type":"integer"},"max_chars":{"type":"integer"}}}},
 {"name":"memory_save","description":"Save a useful fact to shared memory. Keep it concise and durable; use links for related knowledge.","inputSchema":{"type":"object","properties":{"id":{"type":"string","description":"Existing id to update; omit to create"},"title":{"type":"string"},"body":{"type":"string"},"kind":{"type":"string"},"collection":{"type":"string","description":"For personal notes: the group it belongs in, like 'Watch list'. Omit to let it sort itself."},"links":{"type":"array","items":{"type":"string"}}},"required":["title","body"]}},
 {"name":"memory_undo","description":"Undo the latest saved change, optionally limited to one memory id.","inputSchema":{"type":"object","properties":{"id":{"type":"string"}}}},
]

TOOL_LOCK = threading.Lock()


def run_tool(name, a, agent=None, session=None):
    """Run one MCP tool and record which assistant used it. Shared by the MCP loop and the desktop app."""
    with TOOL_LOCK:
        saved = dict(AGENT)
        if agent: AGENT.update(name=agent, session=session)
        try:
            if name=="memory_search":
                result=search_notes(a.get("query",""),a.get("kind","all"),min(int(a.get("limit",15)),50)); touched=[r["id"] for r in result[:10]]; act="search"
            elif name=="memory_brief":
                result=brief(a.get("topic",""),min(int(a.get("limit",10)),25),min(int(a.get("max_chars",4000)),20000)); touched=[f["id"] for f in result["facts"]]; act="brief"
            elif name=="memory_read":
                result=get_note(a.get("id","")) if a.get("id") else None
                if result is None and a.get("title"):
                    db=connect(); row=db.execute("SELECT id FROM notes WHERE title=? COLLATE NOCASE",(a["title"],)).fetchone(); db.close(); result=get_note(row["id"]) if row else None
                result=read_capped(result,a.get("offset",0),a.get("max_chars",MAX_READ)); touched=[result["id"]] if result else []; act="read"
            elif name=="memory_save": result=save_note(a); touched=[result["id"]]; act="save"
            elif name=="memory_undo": result=undo_last(a.get("id")); touched=[result["id"]] if result and result.get("id") else []; act="undo"
            else: raise ValueError("unknown tool")
            if touched: db=connect(); log_access(db,touched,act); db.close()
            return result
        finally:
            AGENT.clear(); AGENT.update(saved)


APP_URL = "http://127.0.0.1:8764"


def call_app(name, args):
    """Hand a tool call to the desktop app, which owns the vault; open the app if it isn't running."""
    import urllib.request, urllib.error, subprocess
    body = json.dumps({"tool": name, "args": args, "agent": AGENT["name"], "session": AGENT["session"]}).encode()
    for attempt in range(40):
        try:
            req = urllib.request.Request(APP_URL + "/api/tool", data=body, headers={"Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=60) as r: return json.loads(r.read())
        except urllib.error.HTTPError as e: raise ValueError(json.loads(e.read() or b"{}").get("error", str(e)))
        except (urllib.error.URLError, ConnectionError):
            if attempt == 0: subprocess.run(["open", "-g", "-b", "local.memoryatlas.app"], check=False)
            time.sleep(0.25)
    raise ValueError("The Memory Atlas app isn't running and didn't start. Open it and try again.")


def mcp():
    def respond(obj): sys.stdout.write(json.dumps(obj,ensure_ascii=False)+"\n"); sys.stdout.flush()
    for line in sys.stdin:
        try:
            msg=json.loads(line); method=msg.get("method"); ident=msg.get("id")
            if method=="notifications/initialized": continue
            if method=="initialize":
                client=str(msg.get("params",{}).get("clientInfo",{}).get("name","")).lower()
                AGENT["name"]="claude" if "claude" in client else "codex" if "codex" in client else (client or "ai")
                AGENT["session"]=f"{AGENT['name']}-{os.getpid()}-{int(time.time())%100000}"
                respond({"jsonrpc":"2.0","id":ident,"result":{"protocolVersion":msg.get("params",{}).get("protocolVersion","2024-11-05"),"capabilities":{"tools":{}},"serverInfo":{"name":"memory-atlas","version":"1.0.0"}}})
            elif method=="ping": respond({"jsonrpc":"2.0","id":ident,"result":{}})
            elif method=="tools/list": respond({"jsonrpc":"2.0","id":ident,"result":{"tools":TOOLS}})
            elif method=="tools/call":
                p=msg.get("params",{}); a=p.get("arguments",{}); name=p.get("name")
                result=call_app(name,a) if VAULT_SETTING.is_file() else run_tool(name,a)
                respond({"jsonrpc":"2.0","id":ident,"result":{"content":[{"type":"text","text":json.dumps(result,ensure_ascii=False)}]}})
            elif ident is not None: respond({"jsonrpc":"2.0","id":ident,"error":{"code":-32601,"message":"Method not found"}})
        except Exception as exc:
            if 'ident' in locals() and ident is not None: respond({"jsonrpc":"2.0","id":ident,"error":{"code":-32603,"message":str(exc)}})


def main():
    parser=argparse.ArgumentParser(); parser.add_argument("command",choices=["serve","mcp","import","export-vault","stats"],nargs="?",default="serve"); parser.add_argument("--port",type=int,default=8764); parser.add_argument("--force",action="store_true"); args=parser.parse_args()
    if args.command=="serve": serve(port=args.port)
    elif args.command=="mcp": mcp()
    elif args.command=="import": import_vault(args.force)
    elif args.command=="export-vault": export_vault()
    elif args.command=="stats":
        db=connect(); print(json.dumps({"notes":db.execute("select count(*) from notes").fetchone()[0],"edges":db.execute("select count(*) from edges").fetchone()[0]})); db.close()

if __name__=="__main__": main()
