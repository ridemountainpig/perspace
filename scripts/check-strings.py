#!/usr/bin/env python3
"""Check translations: find strings used in the code that some language hasn't translated yet, and translations whose format specifiers (%@, %ld) don't match.

Usage: python3 scripts/check-strings.py
With --keys, also rewrites every key into Resources/Localization/keys.json (for translators).
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
KEY = re.compile(r'\bL\("((?:[^"\\]|\\.)*)"')
ENTRY = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;\s*$')
SPEC = re.compile(r"%(?:\d+\$)?(@|ld|d|lld|\.\d*f|f)")
# English is the development language: a key is its English text. When the same English text needs different
# translations, the key gets a context suffix, e.g. "Open [status]", and en.lproj maps it back to the English text.
CONTEXT = re.compile(r" \[[a-z ]+\]$")
CJK = re.compile(r"[\u3000-\u30ff\u4e00-\u9fff\uff00-\uffef]")


def source_keys():
    keys = []
    for path in sorted(glob.glob(os.path.join(ROOT, "Sources/Perspace/*.swift"))):
        for m in KEY.finditer(open(path, encoding="utf-8").read()):
            if m.group(1) not in keys:
                keys.append(m.group(1))
    return keys


def specs(text):
    return sorted(SPEC.findall(text))


def main():
    keys = source_keys()
    if "--keys" in sys.argv:
        with open(os.path.join(ROOT, "Resources/Localization/keys.json"), "w", encoding="utf-8") as f:
            json.dump(keys, f, ensure_ascii=False, indent=0)
    problems = 0
    for k in keys:
        if CJK.search(k):
            print(f"Key is not English: {k}")
            problems += 1
    for path in sorted(glob.glob(os.path.join(ROOT, "Resources/Localization/*.lproj/Localizable.strings"))):
        lang = os.path.basename(os.path.dirname(path)).replace(".lproj", "")
        table = {}
        for line in open(path, encoding="utf-8"):
            m = ENTRY.match(line)
            if m:
                table[m.group(1)] = m.group(2)
        # Development language: the key is the English text, so only keys with a context suffix need an entry
        required = [k for k in keys if CONTEXT.search(k)] if lang == "en" else keys
        missing = [k for k in required if k not in table]
        unused = [k for k in table if k not in keys]
        bad = [k for k in keys if k in table and specs(k) != specs(table[k])]
        for k in missing:
            print(f"[{lang}] Missing translation: {k}")
        for k in bad:
            print(f"[{lang}] Format specifiers differ: {k}  →  {table[k]}")
        for k in unused:
            print(f"[{lang}] Unused (can be removed): {k}")
        problems += len(missing) + len(bad)
        print(f"[{lang}] {len(required) - len(missing)}/{len(required)} translated")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
