"""Meaning-based search and memory health, using Model2Vec potion-base-8M in plain Python.

Potion is a static embedding model: a WordPiece vocabulary plus one vector per token, so
an embedding is the normalised sum of token vectors. That needs no numpy and runs on every
Python this app meets (Xcode's 3.9, Homebrew's, and whatever launches the MCP server).
"""
from __future__ import annotations

import array
import hashlib
import json
import re
import struct
import sys
import unicodedata
from pathlib import Path

FRONT = re.compile(r"\A---\s*\n[\s\S]*?\n---\s*\n?")
HEADING = re.compile(r"^#{1,3}\s+(.+)$", re.M)
DAY = re.compile(r"^\d{4}-\d{2}-\d{2}$")
PATH_REF = re.compile(r"`((?:~|/Users/[^/`]+)/[^`*<>{}\n]+)`")  # only backticked paths: unquoted ones lose their spaces


class Potion:
    def __init__(self, folder: Path):
        tokenizer = json.loads((folder / "tokenizer.json").read_text(encoding="utf-8"))
        self.vocab = tokenizer["model"]["vocab"]
        self.unk = self.vocab.get("[UNK]")
        raw = (folder / "model.safetensors").read_bytes()
        size = struct.unpack("<Q", raw[:8])[0]
        meta = json.loads(raw[8:8 + size])["embeddings"]
        start, end = meta["data_offsets"]
        self.dim = meta["shape"][1]
        self.table = array.array("f")
        self.table.frombytes(raw[8 + size + start:8 + size + end])
        self.pieces_cache: dict[str, list[int]] = {}

    def pieces(self, word: str) -> list[int]:
        if word in self.pieces_cache: return self.pieces_cache[word]
        out, start = [], 0
        while start < len(word):
            end, found = len(word), None
            while start < end:
                piece = word[start:end] if start == 0 else "##" + word[start:end]
                if piece in self.vocab: found = self.vocab[piece]; break
                end -= 1
            if found is None: out = [self.unk]; break
            out.append(found); start = end
        self.pieces_cache[word] = out
        return out

    def embed(self, text: str) -> list[float]:
        # BertNormalizer (lowercase, strip accents) + BertPreTokenizer, then WordPiece; 512 tokens like model2vec.
        text = "".join(c for c in unicodedata.normalize("NFD", text.lower()) if unicodedata.category(c) != "Mn")
        ids = [i for w in re.findall(r"\w+|[^\w\s]", text)[:1500] for i in self.pieces(w) if i != self.unk][:512]
        v, d, table = [0.0] * self.dim, self.dim, self.table
        for i in ids: v = [a + b for a, b in zip(v, table[i * d:(i + 1) * d])]
        return unit(v)


def unit(v):
    n = sum(x * x for x in v) ** 0.5
    return [x / n for x in v] if n else v


def dot(a, b): return sum(x * y for x, y in zip(a, b))


_model = None
_warned = False
def model(data_dir: Path) -> Potion | None:
    global _model, _warned
    folder = data_dir / "models" / "potion-base-8M"
    if _model is None and (folder / "model.safetensors").is_file(): _model = Potion(folder)
    if _model is None and not _warned:
        _warned = True  # stderr only: stdout is the MCP protocol channel
        print(f"Memory Atlas: no search model in {folder}; meaning-based search is off. "
              "Run `python3 scripts/install.py` to download it.", file=sys.stderr)
    return _model


def sections(title: str, body: str) -> list[tuple[str, str]]:
    """Split a note into (heading, text) sections; tiny sections fold into the previous one."""
    text = FRONT.sub("", body or "")
    marks = [(m.start(), m.group(1).strip()) for m in HEADING.finditer(text)]
    if not marks or marks[0][0] > 0: marks.insert(0, (0, title))
    out = []
    for i, (start, heading) in enumerate(marks):
        chunk = text[start:marks[i + 1][0] if i + 1 < len(marks) else len(text)].strip()
        if out and len(chunk) < 200: out[-1] = (out[-1][0], out[-1][1] + "\n\n" + chunk)
        elif chunk or not out: out.append((heading, chunk))
    return out


def ensure_index(db, data_dir: Path) -> bool:
    """(Re)embed notes whose title or body changed. Returns False when the model isn't installed."""
    m = model(data_dir)
    if not m: return False
    db.execute("CREATE TABLE IF NOT EXISTS vectors (note_id TEXT NOT NULL, idx INTEGER NOT NULL, heading TEXT, text TEXT, digest TEXT NOT NULL, vec BLOB NOT NULL, PRIMARY KEY(note_id, idx))")
    known = {r[0]: r[1] for r in db.execute("SELECT note_id, digest FROM vectors WHERE idx=0")}
    live = set()
    for row in db.execute("SELECT id, title, body, mime FROM notes").fetchall():
        live.add(row["id"])
        digest = hashlib.sha1((row["title"] + "\0" + (row["body"] or "")).encode()).hexdigest()
        if known.get(row["id"]) == digest: continue
        db.execute("DELETE FROM vectors WHERE note_id=?", (row["id"],))
        parts = [(row["title"], row["title"])] if row["mime"] in ("application/pdf", "text/html") else sections(row["title"], row["body"])
        for idx, (heading, text) in enumerate(parts):
            vec = array.array("f", m.embed(row["title"] + ". " + heading + ". " + text[:4000]))
            db.execute("INSERT INTO vectors VALUES(?,?,?,?,?,?)", (row["id"], idx, heading, text, digest, vec.tobytes()))
    for gone in set(known) - live: db.execute("DELETE FROM vectors WHERE note_id=?", (gone,))
    db.commit()
    return True


def load_vectors(db):
    out = {}
    for r in db.execute("SELECT note_id, idx, heading, text, vec FROM vectors ORDER BY note_id, idx"):
        v = array.array("f"); v.frombytes(r["vec"])
        out.setdefault(r["note_id"], []).append((r["heading"], r["text"], list(v)))
    return out


def semantic_rank(db, data_dir: Path, query: str, floor=0.3):
    """[(note_id, score, best_section_text)] best first, or None without the model."""
    if not query.strip() or not ensure_index(db, data_dir): return None
    q = model(data_dir).embed(query)
    scored = []
    for note_id, parts in load_vectors(db).items():
        best = max(parts, key=lambda p: dot(q, p[2]))
        score = dot(q, best[2])
        if score >= floor: scored.append((note_id, score, best[1]))
    return sorted(scored, key=lambda x: -x[1])


def fuse(keyword_ids: list[str], semantic: list | None, limit: int, demote=frozenset()) -> list[str]:
    """Reciprocal rank fusion: a note found by both kinds of search rises to the top.
    Notes in `demote` (history logs, which repeat every word of the live memory) count half."""
    score = {}
    for rank, i in enumerate(keyword_ids): score[i] = score.get(i, 0) + 1 / (60 + rank)
    for rank, (i, *_rest) in enumerate(semantic or []): score[i] = score.get(i, 0) + 1 / (60 + rank)
    for i in demote & score.keys(): score[i] /= 2
    return sorted(score, key=lambda i: -score[i])[:limit]


def note_vector(parts):
    return unit([sum(col) for col in zip(*(p[2] for p in parts))])


def nearest(v, whole, skip, n, floor):
    """[(score, id)] of the n notes whose whole-note vector is closest to v."""
    if not v: return []
    best = sorted(((dot(v, w), j) for j, w in whole.items() if j != skip), reverse=True)[:n]
    return [(s, j) for s, j in best if s >= floor]


def neighbours(db, data_dir: Path, note_id, n=2, floor=0.8) -> list[str]:
    """Ids of the notes most alike in meaning to note_id; [] without the model."""
    if not ensure_index(db, data_dir): return []
    whole = {i: note_vector(p) for i, p in load_vectors(db).items()}
    return [j for _s, j in nearest(whole.get(note_id), whole, note_id, n, floor)]


def closest(db, data_dir: Path, text: str, among: set, floor=0.75):
    """The id in `among` whose note is most alike in meaning to `text`; None without the model or a close enough match."""
    if not among or not ensure_index(db, data_dir): return None
    whole = {i: note_vector(p) for i, p in load_vectors(db).items() if i in among}
    best = nearest(model(data_dir).embed(text), whole, None, 1, floor)
    return best[0][1] if best else None


SEARCH_ROOTS = ((Path.home() / "Documents" / "code", 3), (Path.home() / "Documents", 2))


def folder_index():
    """Lower-cased folder name -> paths, a few levels under the places projects live."""
    out = {}
    for root, depth in SEARCH_ROOTS:
        level = [root]
        for _ in range(depth):
            nxt = []
            for d in level:
                try: kids = [k for k in d.iterdir() if k.is_dir() and not k.name.startswith(".") and k.name != "node_modules"]
                except OSError: continue
                for k in kids: out.setdefault(k.name.lower(), set()).add(k)
                nxt += kids
            level = nxt
    return out


def relocate(ref: str, index) -> str | None:
    """Where a dead path most likely went: find the first missing folder by name elsewhere, keep the rest."""
    p = Path(ref.rstrip("/")).expanduser()
    parts = p.parts
    for i in range(1, len(parts)):
        if not Path(*parts[:i + 1]).exists(): break
    else: return None
    name = parts[i].lower()
    hits = index.get(name) or index.get(re.sub(r"-[a-z]{2}$", "", name)) or set()
    found = {h.joinpath(*parts[i + 1:]) for h in hits} if len(hits) == 1 else set()
    new = next((f for f in found if f.exists()), None)
    if not new: return None
    home = str(Path.home())
    out = str(new)
    return ("~" + out[len(home):] if ref.startswith("~") and out.startswith(home) else out) + ("/" if ref.endswith("/") else "")


def health(db, data_dir: Path, dismissed: set[str]) -> list[dict]:
    notes = {r["id"]: dict(r) for r in db.execute("SELECT id, title, kind, body, mime FROM notes")}
    linked = {r[0] for r in db.execute("SELECT source_id FROM edges UNION SELECT target_id FROM edges")}
    issues = []
    vectors = load_vectors(db) if ensure_index(db, data_dir) else {}
    whole = {i: note_vector(p) for i, p in vectors.items()}

    def similar(note_id, n=3, floor=0.45):
        return [{"id": j, "title": notes[j]["title"], "kind": notes[j]["kind"], "score": round(s, 2)} for s, j in nearest(whole.get(note_id), whole, note_id, n, floor)]
    index = None

    ids = sorted(whole)
    for a_i, a in enumerate(ids):
        for b in ids[a_i + 1:]:
            # History logs are snapshots of one memory over time, so they are alike by design.
            if notes[a]["kind"] != notes[b]["kind"] or notes[a]["mime"] != notes[b]["mime"] or notes[a]["kind"] == "history": continue
            s = dot(whole[a], whole[b])
            # A shared title alone is not enough: a PDF and its HTML source share one and nothing else.
            if s >= 0.97 or (s >= 0.8 and notes[a]["title"].casefold() == notes[b]["title"].casefold()):
                issues.append({"type": "duplicate", "key": f"dup:{min(a, b)}:{max(a, b)}", "score": round(s, 2),
                               "notes": [{"id": x, "title": notes[x]["title"], "kind": notes[x]["kind"]} for x in (a, b)]})
    for i, n in notes.items():
        # Daily notes (titled YYYY-MM-DD) are a journal, not knowledge waiting to be connected.
        if i not in linked and n["mime"] not in ("application/pdf",) and not DAY.match(n["title"]):
            issues.append({"type": "orphan", "key": f"orphan:{i}", "note": {"id": i, "title": n["title"], "kind": n["kind"]}, "suggest": similar(i)})
        # History records what was true then; a path it names may have moved since without anything to fix.
        missing = [] if n["kind"] == "history" else sorted({p.rstrip(".") for p in PATH_REF.findall(n["body"] or "") if not Path(p.rstrip(".")).expanduser().exists()})
        if missing:
            index = index if index is not None else folder_index()
            fix = {m: new for m in missing if (new := relocate(m, index))}
            issues.append({"type": "stale", "key": f"stale:{i}:{hashlib.sha1('|'.join(missing).encode()).hexdigest()[:8]}",
                           "note": {"id": i, "title": n["title"], "kind": n["kind"]}, "paths": missing[:6], "fix": fix})
        parts = vectors.get(i, [])
        if len(parts) >= 2:
            # Best cut: the boundary where the two halves are least alike, if both halves are substantial.
            best = None
            for cut in range(1, len(parts)):
                left, right = parts[:cut], parts[cut:]
                if sum(len(p[1]) for p in left) < 300 or sum(len(p[1]) for p in right) < 300: continue
                s = dot(note_vector(left), note_vector(right))
                if best is None or s < best[0]: best = (s, cut)
            if best and best[0] < 0.5:
                issues.append({"type": "split", "key": f"split:{i}:{best[1]}", "note": {"id": i, "title": n["title"], "kind": n["kind"]},
                               "at": best[1], "score": round(best[0], 2), "parts": [p[0] for p in parts]})
    order = {"duplicate": 0, "split": 1, "stale": 2, "orphan": 3}
    return sorted((x for x in issues if x["key"] not in dismissed), key=lambda x: order[x["type"]])
