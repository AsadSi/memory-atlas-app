import importlib
import os
import sys
from datetime import date, timedelta
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "scripts")]
# The search model, if installed; CI points MEMORY_ATLAS_TEST_MODELS at the one it downloads.
MODELS = Path(os.environ.get("MEMORY_ATLAS_TEST_MODELS", Path.home() / "Documents" / "Memory Atlas" / "models"))


@pytest.fixture
def atlas(tmp_path, monkeypatch):
    if MODELS.exists(): (tmp_path / "models").symlink_to(MODELS)
    monkeypatch.setenv("MEMORY_ATLAS_HOME", str(tmp_path))
    import atlas as mod
    return importlib.reload(mod)


def test_toggle_flips_one_task_and_rejects_stale_lines(atlas):
    n = atlas.save_note({"title": "list", "kind": "note", "body": "---\na: b\n---\n- [ ] one\n- [x] two"})
    assert atlas.toggle_task(n["id"], 3)["body"].endswith("- [x] one\n- [x] two")
    assert atlas.toggle_task(n["id"], 4)["body"].endswith("- [x] one\n- [ ] two")
    with pytest.raises(ValueError): atlas.toggle_task(n["id"], 0)
    with pytest.raises(ValueError): atlas.toggle_task(n["id"], 99)


def test_sorter_cases_shared_with_the_phone(atlas):
    import json
    cases = json.loads((ROOT / "tests" / "sorter_cases.json").read_text())
    for case in cases["sort"]:
        assert atlas.sort_title(case["title"], [tuple(x) for x in case["notes"]]) == case["expect"], case["why"]
    for case in cases["group"]:
        got = atlas.group_title(case["title"], [tuple(x) for x in case["unsorted"]])
        assert (list(got) if got else None) == case["expect"], case["why"]


def test_unsorted_notes_group_and_the_sort_pass_sorts_what_fits(atlas):
    a = atlas.save_note({"title": "I love haya", "kind": "personal", "body": "", "collection": ""})
    b = atlas.save_note({"title": "watchlist", "kind": "personal", "body": "- [ ] Bleach", "collection": ""})
    lone = atlas.save_note({"title": "Agenda", "kind": "personal", "body": "", "collection": ""})
    w = atlas.capture("watch naruto")
    c = atlas.capture("haya is cool")  # nothing fits, so it starts Haya with the unsorted note it shares a word with
    assert c["collection"] == "Haya" and atlas.get_note(a["id"])["collection"] == "Haya"
    assert atlas.sort_unsorted() == {"sorted": 1}
    assert atlas.get_note(b["id"])["collection"] == "Watch list" and atlas.get_note(b["id"])["body"] == "- [ ] Bleach"
    assert atlas.get_note(lone["id"])["collection"] is None and w["collection"] == "Watch list"
    assert atlas.parse_vault_note(atlas.vault_note_path(a["id"], a["title"], "personal"))["collection"] == "Haya"
    assert atlas.undo_last(b["id"])["collection"] is None


def test_new_notes_sort_themselves_and_search_finds_the_collection(atlas):
    a = atlas.capture("watch naruto")
    b = atlas.capture("watch one piece\nafter work, maybe")
    assert (a["kind"], a["collection"], b["collection"]) == ("personal", "Watch list", "Watch list")
    assert (b["title"], b["body"]) == ("watch one piece", "after work, maybe\n")
    assert {a["id"], b["id"]} <= {x["id"] for x in atlas.search_notes("watch list")[:2]}
    # Moving notes teaches the sorter; an edit without a collection keeps the note where it is.
    for n in (a, b): atlas.save_note({"id": n["id"], "title": n["title"], "kind": "personal", "body": n["body"], "collection": "Anime"})
    assert atlas.capture("watch frieren")["collection"] == "Anime"
    assert atlas.save_note({"id": a["id"], "title": "watch naruto", "kind": "personal", "body": "edited"})["collection"] == "Anime"
    assert atlas.undo_last(a["id"])["collection"] == "Anime" and atlas.capture("nothing to go on")["collection"] is None
    assert atlas.save_note({"title": "an AI fact", "kind": "memory", "body": "x"})["collection"] is None
    with pytest.raises(ValueError): atlas.capture("  ")


def test_collection_round_trips_through_the_file_and_old_files_still_parse(atlas):
    import base64, json
    n = atlas.capture("buy milk")
    path = atlas.vault_note_path(n["id"], n["title"], "personal")
    assert atlas.parse_vault_note(path)["collection"] == "Shopping"
    token = base64.urlsafe_b64encode(json.dumps({"id": "n-old", "title": "old", "kind": "personal", "by": "you"}).encode()).decode().rstrip("=")
    old = path.parent / "old-n-old.md"; old.write_text(f"<!-- memory-atlas:{token} -->\nwritten before collections\n")
    assert atlas.parse_vault_note(old)["collection"] is None


def test_a_phone_note_keeps_its_links_and_is_sorted_on_the_mac(atlas):
    import base64, json
    naruto = atlas.capture("watch naruto")
    target = atlas.vault_note_path(naruto["id"], naruto["title"], "personal")
    token = base64.urlsafe_b64encode(json.dumps({"id": "n-phone0000001", "title": "watch bleach", "kind": "personal", "by": "you"}).encode()).decode().rstrip("=")
    phone = target.parent / "watch-bleach-000001.md"
    phone.write_text(f"<!-- memory-atlas:{token} -->\nfrom the phone\n\n<!-- memory-atlas-links:start -->\n- [[{target.stem}|watch naruto]]\n<!-- memory-atlas-links:end -->\n")
    got = atlas.get_note("n-phone0000001")
    assert got["collection"] == "Watch list" and [x["id"] for x in got["links"]] == [naruto["id"]]
    text = phone.read_text()
    assert "from the phone" in text and f"[[{target.stem}|watch naruto]]" in text and atlas.parse_vault_note(phone)["collection"] == "Watch list"


def test_today_groups_by_due_and_priority(atlas):
    t = date.today()
    atlas.save_note({"title": "plan", "kind": "note", "body": "\n".join([
        f"- [ ] late due:{t - timedelta(days=1)}", f"- [ ] now due:{t}", f"- [ ] soon due:{t + timedelta(days=3)}",
        f"- [ ] far due:{t + timedelta(days=30)}", "- [ ] !urgent", f"- [x] done due:{t}", "- [ ] bad due:2026-13-40"])})
    got = [(x["group"], x["text"]) for x in atlas.today_tasks()]
    assert got == [("overdue", "late"), ("today", "now"), ("week", "soon"), ("top", "urgent")]


def test_pin_toggles(atlas):
    n = atlas.save_note({"title": "p", "kind": "note", "body": "x"})
    assert atlas.toggle_pin(n["id"]) == {"pinned": True} and atlas.get_note(n["id"])["pinned"]
    assert atlas.toggle_pin(n["id"]) == {"pinned": False}


def test_repath_and_relocate(atlas, tmp_path):
    import semantic
    (tmp_path / "code" / "clients" / "smartfilm").mkdir(parents=True)
    index = {"smartfilm": {tmp_path / "code" / "clients" / "smartfilm"}}
    assert semantic.relocate(f"{tmp_path}/code/smartfilm-dk", index) == f"{tmp_path}/code/clients/smartfilm"
    assert semantic.relocate(f"{tmp_path}/code/nothing-here", index) is None
    n = atlas.save_note({"title": "s", "kind": "memory", "body": "Repo `~/old/smartfilm-dk`."})
    out = atlas.health_action({"action": "repath", "id": n["id"], "old": "~/old/smartfilm-dk", "new": "~/code/clients/smartfilm"})
    assert "`~/code/clients/smartfilm`" in out["body"]
    with pytest.raises(ValueError): atlas.health_action({"action": "repath", "id": n["id"], "old": "~/old/smartfilm-dk", "new": "x"})


@pytest.mark.skipif(not MODELS.exists(), reason="embedding model not installed")
def test_health_links_several_at_once(atlas):
    a, b, c = (atlas.save_note({"title": t, "kind": "memory", "body": t, "links": []}) for t in ("alone", "first", "second"))
    out = atlas.health_action({"action": "link", "source": a["id"], "targets": [b["id"], c["id"]]})
    assert {x["id"] for x in out["links"]} == {b["id"], c["id"]}
    with pytest.raises(ValueError): atlas.health_action({"action": "link", "source": a["id"], "targets": []})


def test_pins_and_dismissals_live_in_the_vault_state_file(atlas):
    import json
    a = atlas.save_note({"title": "a", "kind": "memory", "body": "a", "links": []})
    b = atlas.save_note({"title": "b", "kind": "memory", "body": "b", "links": []})
    atlas.toggle_pin(a["id"]); atlas.health_action({"action": "dismiss", "key": "orphan:x"})
    assert json.loads(atlas.STATE.read_text()) == {"pinned": [a["id"]], "dismissed": ["orphan:x"]}
    # The phone rewrites the file: its pins win, and ids the Mac doesn't know are ignored.
    atlas.STATE.write_text(json.dumps({"pinned": [b["id"], "n-unknown"], "dismissed": []}))
    db = atlas.connect(); atlas.read_state(db)
    assert [r[0] for r in db.execute("SELECT note_id FROM pinned")] == [b["id"]]; db.close()
    atlas.toggle_pin(a["id"])
    assert json.loads(atlas.STATE.read_text()) == {"pinned": sorted([a["id"], b["id"]]), "dismissed": []}


def test_vault_marker_records_who_wrote_it(atlas):
    import base64, json, re
    n = atlas.save_note({"title": "m", "kind": "memory", "body": "x", "links": []})
    token = re.search(r"memory-atlas:([A-Za-z0-9_=-]+)", atlas.vault_note_path(n["id"], "m", "memory").read_text()).group(1)
    assert json.loads(base64.urlsafe_b64decode(token + "=" * (-len(token) % 4)))["by"] == "you"


@pytest.mark.skipif(not MODELS.exists(), reason="embedding model not installed")
def test_auto_link_on_create_only(atlas):
    text = "Sourdough bread baking: feed the starter, autolyse the flour and water, stretch and fold, cold proof overnight, bake in a dutch oven at 250C."
    a = atlas.save_note({"title": "Sourdough method", "kind": "personal", "body": text})
    b = atlas.save_note({"title": "Sourdough notes", "kind": "personal", "body": text + " Score the loaf before baking."})
    assert a["id"] in [x["id"] for x in b["links"]]
    c = atlas.save_note({"title": "Bread chosen", "kind": "personal", "body": text, "links": []})
    assert c["links"] == []
    short = atlas.save_note({"title": "Sourdough", "kind": "personal", "body": "bread"})
    assert short["links"] == []


def test_vault_edits_persist_and_deleted_files_delete(atlas):
    n = atlas.save_note({"title": "edited outside", "kind": "memory", "body": "before"})
    path = Path(atlas.connect().execute("SELECT source_key FROM notes WHERE id=?", (n["id"],)).fetchone()[0])
    path.write_text(path.read_text().replace("before", "after"))
    atlas.get_note(n["id"])  # a read path syncs, then closes its connection
    assert "after" in atlas.connect().execute("SELECT body FROM notes WHERE id=?", (n["id"],)).fetchone()[0]
    path.unlink()
    assert atlas.get_note(n["id"]) is None
    assert atlas.undo_last(n["id"])  # deletion is recorded, so it can be undone


def test_delete_removes_note_and_file_and_undo_restores_them(atlas):
    a = atlas.save_note({"title": "keeper", "kind": "memory", "body": "stays"})
    b = atlas.save_note({"title": "doomed", "kind": "memory", "body": "goes", "links": [a["id"]]})
    atlas.save_note({"id": a["id"], "title": "keeper", "kind": "memory", "body": "stays", "links": [b["id"]]})
    path = Path(atlas.connect().execute("SELECT source_key FROM notes WHERE id=?", (b["id"],)).fetchone()[0])
    assert atlas.delete(b["id"]) == {"ok": True, "id": b["id"]}
    assert atlas.get_note(b["id"]) is None and not path.exists()
    trashed = atlas.TRASH / path.name
    assert trashed.is_file() and [x["id"] for x in atlas.trash()] == [b["id"]]
    atlas.get_note(a["id"])  # a sync must not re-import the trashed file
    assert atlas.get_note(b["id"]) is None
    with pytest.raises(ValueError): atlas.delete(b["id"])
    restored = atlas.undo_last(b["id"])
    assert restored["title"] == "doomed"
    assert b["id"] in {x["id"] for x in atlas.get_note(a["id"])["links"]}
    assert Path(atlas.connect().execute("SELECT source_key FROM notes WHERE id=?", (b["id"],)).fetchone()[0]) == path
    assert path.is_file() and not trashed.exists() and atlas.trash() == []


def test_vault_setting_conflict_copies_and_unreachable_vault(atlas, tmp_path):
    n = atlas.save_note({"title": "clash", "kind": "memory", "body": "old"})
    path = Path(atlas.connect().execute("SELECT source_key FROM notes WHERE id=?", (n["id"],)).fetchone()[0])
    copy = path.with_name(path.stem + " 2.md")  # iCloud's name for the other side of a clash
    copy.write_text(path.read_text().replace("old", "newer"))
    os.utime(path, (1, 1))
    assert "newer" in atlas.get_note(n["id"])["body"]
    # Pointing at a vault folder that shows nothing (not synced yet) must not delete anything.
    (tmp_path / "vault-path").write_text(str(tmp_path / "empty-vault"))
    (tmp_path / "empty-vault").mkdir()
    import importlib; mod = importlib.reload(atlas)
    assert mod.ATLAS_VAULT == tmp_path / "empty-vault"
    assert mod.get_note(n["id"]) is not None


def test_desktop_app_runs_tools_for_assistants(atlas):
    import http.client, json as js, threading
    atlas.save_note({"title": "bridge", "kind": "memory", "body": "reached through the app"})
    server = atlas.ThreadingHTTPServer(("127.0.0.1", 0), atlas.Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    c = http.client.HTTPConnection("127.0.0.1", server.server_port)
    c.request("POST", "/api/tool", body=js.dumps({"tool": "memory_search", "args": {"query": "bridge"}, "agent": "claude", "session": "s1"}),
              headers={"Host": f"127.0.0.1:{server.server_port}", "Content-Type": "application/json"})
    found = js.loads(c.getresponse().read())
    assert found[0]["title"] == "bridge"
    assert atlas.connect().execute("SELECT agent FROM access ORDER BY id DESC").fetchone()[0] == "claude"
    assert atlas.AGENT["name"] == "you"  # the app's own identity is restored after the call
    server.shutdown()


def test_api_refuses_other_sites(atlas):
    import http.client, threading
    server = atlas.ThreadingHTTPServer(("127.0.0.1", 0), atlas.Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_port

    def call(method, path, headers, body=None):
        c = http.client.HTTPConnection("127.0.0.1", port); c.request(method, path, body=body, headers=headers)
        return c.getresponse().status

    own = {"Host": f"127.0.0.1:{port}"}
    assert call("GET", "/api/stats", own) == 200
    assert call("GET", "/api/stats", {"Host": f"evil.test:{port}"}) == 403
    assert call("POST", "/api/daily", own | {"Content-Type": "text/plain"}, "{}") == 403
    assert call("POST", "/api/daily", own | {"Content-Type": "application/json", "Origin": "https://evil.test"}, "{}") == 403
    assert call("POST", "/api/daily", own | {"Content-Type": "application/json", "Origin": f"http://127.0.0.1:{port}"}, "{}") == 200
    server.shutdown()


def test_installer_handles_missing_claude_md(tmp_path, monkeypatch):
    import install
    monkeypatch.setattr(install, "HOME", tmp_path)
    install.install_claude_memory_instructions()
    assert "## Memory Atlas" in (tmp_path / ".claude" / "CLAUDE.md").read_text()


def test_short_words_only_match_whole_words(atlas):
    atlas.save_note({"title": "Deploy rule", "kind": "rule", "body": "Run the restore drill on the helper box first."})
    assert atlas.search_notes("does he like it") == []  # "he" must not prefix-match "helper"
    assert [r["title"] for r in atlas.search_notes("helpe")] == ["Deploy rule"]


def test_read_of_a_missing_memory_says_so(atlas):
    n = atlas.save_note({"title": "Coffee", "kind": "personal", "body": "Oat flat white."})
    assert atlas.run_tool("memory_read", {"title": "coffee"})["id"] == n["id"]
    assert atlas.run_tool("memory_read", {"id": "Coffee"})["id"] == n["id"]
    with pytest.raises(ValueError, match="memory_search"): atlas.run_tool("memory_read", {"id": "n-nope"})
