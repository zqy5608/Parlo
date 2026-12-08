"""Keeps the string catalogs in step with the code.

Xcode adds new strings to a catalog when you build in the IDE; builds from
the command line do not. This script reads the strings the compiler
extracted (the .stringsdata files of the last build) and compares them with
the catalog of one target and table.

    python3 tools/sync_strings.py <DerivedData>                   # list missing and stale keys
    python3 tools/sync_strings.py <DerivedData> --add zh.json     # add keys with Chinese
    python3 tools/sync_strings.py <DerivedData> --prune           # remove stale keys
    python3 tools/sync_strings.py <DerivedData> --target ParloWidgets ...
    python3 tools/sync_strings.py <DerivedData> --table AppShortcuts ...

Targets: Parlo (default), ParloWidgets, ParloShare. Tables: Localizable
(default) and, for Parlo, AppShortcuts (the Siri and Spotlight phrases).

zh.json maps each English key to its Simplified Chinese translation. A value
can also be:
  null                                               a key not to translate
  ["…", "…"]                                         the phrases of an AppShortcuts key
  {"zh-Hans": …, "en": …}                            values per language, where a
                                                     {"one": "…", "other": "…"}
                                                     object gives plural forms
"""

import glob
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOGS = {
    ("Parlo", "Localizable"): ROOT / "Parlo/Resources/Localizable.xcstrings",
    ("Parlo", "AppShortcuts"): ROOT / "Parlo/Resources/AppShortcuts.xcstrings",
    ("ParloWidgets", "Localizable"): ROOT / "ParloWidgets/Localizable.xcstrings",
    ("ParloShare", "Localizable"): ROOT / "ParloShare/Localizable.xcstrings",
}


def option(name, default):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv else default


def extracted_keys(derived_data, target, table):
    pattern = f"{derived_data}/Build/Intermediates.noindex/Parlo.build/*/{target}.build/Objects-normal/*/*.stringsdata"
    paths = glob.glob(pattern)
    if not paths:
        sys.exit(f"No .stringsdata for {target} under {derived_data}; build the app first.")
    keys = {}
    for path in paths:
        data = json.loads(Path(path).read_text())
        for entry in data.get("tables", {}).get(table, []):
            keys.setdefault(entry["key"], entry.get("comment"))
    return keys


def unit(value):
    """A translated value: text, a list of phrases, or plural forms."""
    if isinstance(value, list):
        return {"stringSet": {"state": "translated", "values": value}}
    if isinstance(value, dict):
        return {"variations": {"plural": {form: unit(text) for form, text in value.items()}}}
    return {"stringUnit": {"state": "translated", "value": value}}


def add(strings, keys, translations):
    for key, value in translations.items():
        entry = strings.setdefault(key, {})
        if keys.get(key):
            entry["comment"] = keys[key]
        if value is None:
            entry["shouldTranslate"] = False
            continue
        localizations = entry.setdefault("localizations", {})
        languages = value if isinstance(value, dict) else {"zh-Hans": value}
        for language, text in languages.items():
            localizations[language] = unit(text)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    target = option("--target", "Parlo")
    table = option("--table", "Localizable")
    path = CATALOGS.get((target, table))
    if path is None:
        sys.exit(f"No catalog for {target}/{table}.")

    keys = extracted_keys(sys.argv[1], target, table)
    catalog = json.loads(path.read_text()) if path.exists() else {"sourceLanguage": "en", "strings": {}, "version": "1.0"}
    strings = catalog["strings"]

    missing = sorted(k for k in keys if k not in strings)
    stale = sorted(k for k in strings if k not in keys)
    untranslated = sorted(
        k for k, v in strings.items()
        if k in keys and "zh-Hans" not in v.get("localizations", {}) and v.get("shouldTranslate", True)
    )

    if "--add" in sys.argv:
        translations = json.loads(Path(option("--add", "")).read_text())
        add(strings, keys, translations)
        missing = [k for k in missing if k not in translations]
        untranslated = [k for k in untranslated if k not in translations]

    if "--prune" in sys.argv:
        for key in stale:
            del strings[key]
        print(f"Removed {len(stale)} stale keys.")
        stale = []

    if "--add" in sys.argv or "--prune" in sys.argv:
        catalog["strings"] = dict(sorted(strings.items(), key=lambda item: item[0].lower()))
        path.write_text(json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : ")) + "\n")

    print(json.dumps({"missing": missing, "untranslated": untranslated, "stale": stale}, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
