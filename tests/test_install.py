import importlib
import json
import struct
import subprocess
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "scripts")]
SECTION = "## Memory Atlas\nUse the shared memory."


@pytest.fixture
def install(tmp_path, monkeypatch):
    monkeypatch.setenv("MEMORY_ATLAS_HOME", str(tmp_path))
    import install as mod
    return importlib.reload(mod)


def test_only_the_memory_section_is_replaced(install):
    text = "# Rules\n\n## Memory\nold memory text\n### detail\nmore old\n\n## Git\nnever force-push\n\n# Other\nkeep me\n"
    out = install.replace_memory_section(text, SECTION)
    assert "old memory text" not in out and "more old" not in out
    assert out.startswith("# Rules\n\n## Memory Atlas\nUse the shared memory.\n")
    assert "## Git\nnever force-push" in out and "# Other\nkeep me" in out


def test_memory_section_at_top_and_at_end(install):
    assert install.replace_memory_section("## Memory\nold\n", SECTION) == SECTION + "\n"
    assert install.replace_memory_section("## Memory\nold\n## Next\nx\n", SECTION) == SECTION + "\n\n## Next\nx\n"
    assert install.replace_memory_section("## Memory Atlas\nx\n## Memoryless\ny\n", SECTION) is None


def fake_model_files():
    vocab = {"[UNK]": 0, "hello": 1}
    header = json.dumps({"embeddings": {"dtype": "F32", "shape": [2, 2], "data_offsets": [0, 16]}}).encode()
    weights = struct.pack("<4f", 0, 0, 1, 0)
    return {"tokenizer.json": json.dumps({"model": {"vocab": vocab}}).encode(),
            "model.safetensors": struct.pack("<Q", len(header)) + header + weights}


def test_install_model_downloads_and_checks(install, tmp_path):
    files = fake_model_files()
    assert install.install_model(fetch=lambda url: files[url.rsplit("/", 1)[1]])
    folder = tmp_path / "models" / "potion-base-8M"
    assert (folder / "model.safetensors").read_bytes() == files["model.safetensors"]
    assert install.install_model(fetch=lambda url: pytest.fail("already installed, must not download"))


def test_broken_model_download_leaves_nothing_behind(install, tmp_path, capsys):
    assert not install.install_model(fetch=lambda url: b"<html>rate limited</html>")
    assert not any((tmp_path / "models" / "potion-base-8M").iterdir())
    assert "WARNING" in capsys.readouterr().out


def test_mcp_fails_fast_when_the_app_is_not_installed(tmp_path, monkeypatch):
    monkeypatch.setenv("MEMORY_ATLAS_HOME", str(tmp_path))
    import atlas
    atlas = importlib.reload(atlas)
    import urllib.request
    def refuse(*a, **k): raise urllib.error.URLError("connection refused")
    monkeypatch.setattr(urllib.request, "urlopen", refuse)
    monkeypatch.setattr(subprocess, "run", lambda *a, **k: subprocess.CompletedProcess(a, 1))
    monkeypatch.setattr(atlas.time, "sleep", lambda s: pytest.fail("must not wait for an app that isn't installed"))
    with pytest.raises(ValueError, match="isn't installed"):
        atlas.call_app("memory_search", {"query": "x"})
