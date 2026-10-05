#!/usr/bin/env python3
"""Idempotently register Memory Atlas with Claude Code and Codex."""
import json
import shutil
from datetime import datetime
from pathlib import Path

HOME=Path.home()
PROJECT=Path(__file__).resolve().parent.parent
COMMAND=shutil.which("python3") or "/usr/bin/python3"

def backup(path):
    if path.exists():
        dest=path.with_name(path.name+".memory-atlas-"+datetime.now().strftime("%Y%m%d-%H%M%S")+".bak")
        shutil.copy2(path,dest)

def install_claude():
    path=HOME/".claude.json"
    data=json.loads(path.read_text()) if path.exists() else {}
    servers=data.setdefault("mcpServers",{})
    wanted={"type":"stdio","command":COMMAND,"args":[str(PROJECT/"atlas.py"),"mcp"],"env":{}}
    if servers.get("memory-atlas")==wanted:
        print("Claude Code already has Memory Atlas configured."); return
    backup(path); servers["memory-atlas"]=wanted
    tmp=path.with_suffix(".json.tmp"); tmp.write_text(json.dumps(data,indent=2,ensure_ascii=False)+"\n"); tmp.chmod(0o600); tmp.replace(path)
    print("Registered Memory Atlas in ~/.claude.json")

def install_codex():
    path=HOME/".codex"/"config.toml"
    text=path.read_text() if path.exists() else ""
    header="[mcp_servers.memory-atlas]"
    block=f'{header}\ncommand = {json.dumps(COMMAND)}\nargs = [{json.dumps(str(PROJECT/"atlas.py"))}, "mcp"]\ncwd = {json.dumps(str(PROJECT))}\n'
    if header in text:
        start=text.index(header); end=text.find("\n[",start+1)
        if end==-1: end=len(text)
        if text[start:end].strip()==block.strip():
            print("Codex already has Memory Atlas configured."); return
        backup(path); text=text[:start]+block+text[end:]
    else:
        backup(path); text=text.rstrip()+"\n\n"+block
    path.parent.mkdir(parents=True,exist_ok=True)
    tmp=path.with_suffix(".toml.tmp"); tmp.write_text(text); tmp.replace(path)
    print("Registered Memory Atlas in ~/.codex/config.toml")

def install_instructions(path, marker, section, label):
    text=path.read_text() if path.exists() else "# User instructions\n"
    if marker in text:
        print(f"{label} shared-memory guidance already exists."); return
    backup(path); path.parent.mkdir(parents=True,exist_ok=True); path.write_text(text.rstrip()+"\n\n"+section.strip()+"\n")
    print(f"Added shared-memory guidance to {path}")

def install_claude_memory_instructions():
    path=HOME/".claude"/"CLAUDE.md"
    path.parent.mkdir(parents=True,exist_ok=True)
    text=path.read_text() if path.exists() else ""
    start=text.find("\n## Memory\n")
    section="""## Memory Atlas
Memory Atlas (`memory-atlas` MCP) is the shared source of durable memory for Claude and Codex. Search it when preferences, project context, or previous decisions could matter. Save concise durable facts when useful; update the matching memory and link related ideas. Do not save transient status unless it is clearly labeled and kept current. The local app shows and can undo saved changes.

New project: `/start-project`."""
    if start>=0:
        backup(path)
        path.write_text(text[:start+1]+section+"\n")
        print("Replaced Claude's per-project memory instructions with Memory Atlas guidance.")
    elif "## Memory Atlas" not in text:
        backup(path); path.write_text(text.rstrip()+"\n\n"+section+"\n")
        print("Added Memory Atlas guidance to Claude instructions.")

if __name__=="__main__":
    install_claude()
    install_claude_memory_instructions()
    try: install_codex()
    except PermissionError: print("Codex global config is read-only here; run this installer from Terminal to enable global Codex access.")
    try: install_instructions(HOME/".codex"/"AGENTS.md", "## Shared memory", """## Shared memory
Use the `memory-atlas` MCP tools as the shared memory for durable user preferences, project context, and reusable decisions. Search before relying on remembered context; save only concise, durable facts that will help future work. Update an existing memory when it is the right home, and use links to connect related entries. The local Memory Atlas app shows and can undo saved changes.""", "Codex")
    except PermissionError: print("Codex global instructions are read-only here; the project AGENTS.md contains this guidance.")
