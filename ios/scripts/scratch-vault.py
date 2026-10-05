#!/usr/bin/env python3
"""Write a fake vault in the Mac's file format, for load-testing the iPhone app. Never point it at a real vault.

usage: scratch-vault.py <empty or new folder> [count=500]
"""
import base64, json, random, sys, hashlib, datetime
from pathlib import Path

KINDS = {"memory": "Memories", "history": "History", "personal": "Personal", "rule": "Rules", "playbook": "Playbooks", "note": "Notes"}
WEIGHTS = [40, 25, 10, 8, 7, 10]
WORDS = "atlas river copper lantern orbit signal harbor ember glass meadow cipher drift summit quartz willow vector beacon tundra".split()

def slug(s):
    import re
    return (re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-") or "memory")[:72]

def main(root, count):
    root = Path(root)
    if root.exists() and any(root.iterdir()): sys.exit(f"{root} is not empty; refusing to write into it.")
    random.seed(7)
    today = datetime.date.today()
    notes = []
    for i in range(count):
        kind = random.choices(list(KINDS), WEIGHTS)[0]
        n = random.randint(2, 5)
        title = " ".join(random.sample(WORDS, n)).capitalize() + f" {i}"
        if i % 50 == 0: title = "A deliberately very long title that keeps going to see how labels and cards wrap " + str(i)
        nid = "n-" + hashlib.sha1(f"scratch{i}".encode()).hexdigest()[:14]
        notes.append({"id": nid, "title": title, "kind": kind})
    for i, n in enumerate(notes):
        links = random.sample(notes, random.choice([0, 0, 1, 1, 2, 3, 6])) if i % 9 else []
        links = [l for l in links if l is not n]
        wiki = random.choice(notes)["title"]
        due = (today + datetime.timedelta(days=random.randint(-3, 10))).isoformat()
        body = (f"---\ndescription: Scratch note {i} about {random.choice(WORDS)}\n---\n"
                f"# {n['title']}\n\nSee [[{wiki}]] and https://example.com/{i}.\n\n"
                f"- [ ] follow up {i} due:{due}\n- [x] done thing\n" + ("- [ ] !urgent item\n" if i % 17 == 0 else "")
                + "\n" + " ".join(random.choices(WORDS, k=random.randint(10, 400))) + "\n")
        meta = base64.urlsafe_b64encode(json.dumps({"id": n["id"], "title": n["title"], "kind": n["kind"]}).encode()).decode().rstrip("=")
        head, rest = body.split("---\n", 2)[1], body.split("---\n", 2)[2]
        text = f"---\n{head}---\n<!-- memory-atlas:{meta} -->\n{rest.rstrip()}\n\n<!-- memory-atlas-links:start -->\n"
        for l in sorted(links, key=lambda x: x["title"]):
            text += f"- [[../{KINDS[l['kind']]}/{slug(l['title'])}-{l['id'][-6:]}|{l['title']}]]\n"
        text += "<!-- memory-atlas-links:end -->\n"
        path = root / KINDS[n["kind"]] / f"{slug(n['title'])}-{n['id'][-6:]}.md"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    print(f"Wrote {count} notes to {root}")

if __name__ == "__main__":
    main(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 500)
