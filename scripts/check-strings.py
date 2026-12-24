#!/usr/bin/env python3
"""Compares the values the code passes to each string with the ones its translations read. A translation that reads a
number as an object crashes.
Usage: check-strings.py [--fix], after a build with
`-derivedDataPath .build/LocCheck SWIFT_EMIT_LOC_STRINGS=YES`."""
import json, pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
catalog_path = root / "App/Resources/Localizable.xcstrings"
catalog = json.loads(catalog_path.read_text())
SPEC = re.compile(r"%(?:(\d+)\$)?(@|lld|ld|d|llu|lf|f|\.\d+f)|%%")


def specs(text):
    """{position: type}, and the text with its values left out."""
    found, count = {}, 0
    for match in SPEC.finditer(text):
        if match[0] == "%%":
            continue
        count += 1
        found[int(match[1] or count)] = "@" if match[2] == "@" else "f" if match[2].endswith("f") else "d"
    return found


def words(text):
    return SPEC.sub("%", text).replace("’", "'").replace("“", '"').replace("”", '"')


def units(node):
    if "stringUnit" in node:
        yield node["stringUnit"]
    for group in node.get("variations", {}).values():
        for form in group.values():
            yield from units(form)


used = {}
for data in (root / ".build/LocCheck/Build/Intermediates.noindex/Orca.build").rglob("*.stringsdata"):
    parsed = json.loads(data.read_text())
    for entry in parsed["tables"].get("Localizable", []):
        place = f"{parsed['source'].split('/orca-ios/')[-1]}:{entry['location']['startingLine']}"
        used.setdefault(entry["key"], []).append((place, entry.get("value", entry["key"])))

bad = 0
fixed = 0
for key, places in sorted(used.items()):
    entry = catalog["strings"].get(key)
    wanted = {tuple(sorted(specs(value).items())) for _, value in places}
    if len(wanted) > 1:
        print(f"{key}: the code passes different values\n  " + "\n  ".join(f"{p}  {v!r}" for p, v in places))
        bad += 1
        continue
    code = dict(next(iter(wanted)))
    if entry is None:
        continue
    for locale, node in entry.get("localizations", {}).items():
        for unit in units(node):
            text = unit["value"]
            read = specs(text)
            wrong = {at: kind for at, kind in read.items() if code.get(at) != kind}
            if not wrong:
                continue
            if "--fix" in sys.argv and all(at in code for at in wrong):
                name = {"@": "@", "d": "lld", "f": "lf"}
                count = 0

                def swap(match):
                    global count_
                    if match[0] == "%%":
                        return match[0]
                    count_ += 1
                    at = int(match[1] or count_)
                    return f"%{at}${name[code[at]]}" if at in wrong else match[0]

                count_ = 0
                unit["value"] = SPEC.sub(swap, text)
                fixed += 1
                continue
            bad += 1
            print(f"{places[0][0]}  {key} [{locale}]\n  code {places[0][1]!r}\n  text {text!r}")
    if "--words" in sys.argv:
        english = entry.get("localizations", {}).get("en")
        if english and code and not any(words(u["value"]) == words(places[0][1]) for u in units(english)):
            print(f"{places[0][0]}  {key}\n  code {places[0][1]!r}\n  text {next(units(english))['value']!r}")
if fixed:
    catalog_path.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n")
    print(f"fixed {fixed}")
sys.exit(1 if bad else 0)
