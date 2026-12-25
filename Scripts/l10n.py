#!/usr/bin/env python3
"""Keeps the String Catalogs in sync with the source code.

Usage:
  Scripts/l10n.py            add new keys to the catalogs and report missing translations
  Scripts/l10n.py --check    exit with an error when a key is missing or untranslated (used by CI)

Keys are extracted from L("…") / LF("…") calls in Packages/ScreenshotterKit/Sources/SharedUI and from
String(localized: "…") calls in App/Sources. Translations live in the .xcstrings files themselves — edit them in
Xcode or directly in JSON. See docs/LOCALIZATION.md.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LANGUAGES = ["fr", "tr"]
TARGETS = [
    (ROOT / "Packages/ScreenshotterKit/Sources/SharedUI", ROOT / "Packages/ScreenshotterKit/Sources/SharedUI/Resources/Localizable.xcstrings",
     re.compile(r'\bL[F]?\(\s*"((?:[^"\\]|\\.)*)"')),
    (ROOT / "App/Sources", ROOT / "App/Resources/Localizable.xcstrings",
     re.compile(r'String\(localized:\s*"((?:[^"\\]|\\.)*)"')),
]


def unescape(value: str) -> str:
    return value.encode("utf-8").decode("unicode_escape").encode("latin-1").decode("utf-8")


def extract(directory: Path, pattern: re.Pattern) -> set[str]:
    keys = set()
    for path in directory.rglob("*.swift"):
        for match in pattern.finditer(path.read_text(encoding="utf-8")):
            raw = match.group(1)
            if "\\(" in raw:
                print(f"warning: interpolation in localized key in {path.name}: {raw}", file=sys.stderr)
                continue
            keys.add(unescape(raw))
    return keys


def load(catalog: Path) -> dict:
    if catalog.exists():
        return json.loads(catalog.read_text(encoding="utf-8"))
    return {"sourceLanguage": "en", "strings": {}, "version": "1.0"}


def main() -> int:
    check = "--check" in sys.argv
    problems = 0
    for directory, catalog_path, pattern in TARGETS:
        keys = extract(directory, pattern)
        catalog = load(catalog_path)
        strings = catalog.setdefault("strings", {})
        added = sorted(keys - strings.keys())
        stale = sorted(set(strings.keys()) - keys)
        for key in added:
            strings[key] = {}
        for key in stale:
            strings[key]["extractionState"] = "stale"
        for key in keys:
            strings[key].pop("extractionState", None)
        missing = []
        for key in sorted(keys):
            localizations = strings[key].get("localizations", {})
            for language in LANGUAGES:
                unit = localizations.get(language, {}).get("stringUnit", {})
                if unit.get("state") != "translated" or not unit.get("value"):
                    missing.append((language, key))
        rel = catalog_path.relative_to(ROOT)
        print(f"{rel}: {len(keys)} keys, {len(added)} added, {len(stale)} stale, {len(missing)} missing translations")
        for language, key in missing[:50]:
            print(f"  missing [{language}] {key}")
        if check:
            problems += len(added) + len(missing)
        else:
            catalog["strings"] = dict(sorted(strings.items(), key=lambda item: item[0].lower()))
            catalog_path.parent.mkdir(parents=True, exist_ok=True)
            catalog_path.write_text(json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=False) + "\n", encoding="utf-8")
    problems += check_info_plist_catalog()
    return 1 if problems else 0


def check_info_plist_catalog() -> int:
    """Info.plist keys are not English text, so every entry needs an explicit English value; without one Xcode shows
    the key itself (for example "CFBundleDisplayName" as the app's name)."""
    catalog_path = ROOT / "App/Resources/InfoPlist.xcstrings"
    if not catalog_path.exists():
        return 0
    strings = load(catalog_path).get("strings", {})
    problems = 0
    for key, entry in sorted(strings.items()):
        localizations = entry.get("localizations", {})
        for language in ["en", *LANGUAGES]:
            unit = localizations.get(language, {}).get("stringUnit", {})
            if not unit.get("value"):
                print(f"  missing [{language}] Info.plist value for {key}")
                problems += 1
    print(f"{catalog_path.relative_to(ROOT)}: {len(strings)} keys, {problems} missing values")
    return problems


if __name__ == "__main__":
    sys.exit(main())
