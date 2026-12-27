"""Makes translations.tsv from a table of names: python3 -I translations.py names.json translations.tsv

names.json: {"items": {"<Chinese name>": {"en": "...", "ja": "...", ...}}}. SOURCES.md says where the names come from.
"""

import json
import sys

LANGUAGES = "en zh-tw ja ko es fr ru th vi de id pt tr it".split()
OTHER_CODES = {"zh-tw": "zh-Hant"}

with open(sys.argv[1], encoding="utf-8") as file:
    items = json.load(file)["items"]
rows = {}
for name, names in items.items():
    row = [names[OTHER_CODES.get(code, code)] for code in LANGUAGES]
    if any(not text.strip() or set(text) & set("\t\n{}<>") for text in row):
        sys.exit(f"{name} has a name that is empty or not clean: {row}")
    # one picture that stands for several items: pack.swift puts their names together again
    parts = name.split("／")
    for i, part in enumerate(parts):
        rows[part] = [text.split("／")[i] if len(parts) > 1 else text for text in row]
with open(sys.argv[2], "w", encoding="utf-8") as file:
    for row in [["zh-cn", *LANGUAGES]] + [[name, *rows[name]] for name in sorted(rows)]:
        print("\t".join(row), file=file)
print(len(rows), "names in", len(LANGUAGES), "languages")
