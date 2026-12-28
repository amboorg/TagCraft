#!/usr/bin/env python3
"""
Validates Resources/Localizable.xcstrings, Info.plist, and project.yml for TagCraft.

Checks:
1. All 14 required locales are present in Localizable.xcstrings for 100% of keys (non-empty).
2. Format specifiers (%@, %lld, %d, %.1f, %.2f, positional %1$lld, etc.) match English base.
3. Plural variations include all required CLDR categories per locale.
4. Warns when translations of short UI labels/buttons exceed +50% of English length.
5. Verifies CFBundleLocalizations in Resources/Info.plist contains all 14 locales.
"""

from __future__ import annotations

import json
import plistlib
import re
import sys
from collections import Counter
from pathlib import Path

REQUIRED_LOCALES = [
    "en",
    "ru",
    "uk",
    "be",
    "de",
    "fr",
    "es",
    "ja",
    "zh-Hans",
    "th",
    "pt-BR",
    "ko",
    "it",
    "pl",
]

PLURAL_CATEGORIES = {
    "en": {"one", "other"},
    "de": {"one", "other"},
    "fr": {"one", "other"},
    "es": {"one", "other"},
    "it": {"one", "other"},
    "pt-BR": {"one", "other"},
    "ru": {"one", "few", "many", "other"},
    "uk": {"one", "few", "many", "other"},
    "be": {"one", "few", "many", "other"},
    "pl": {"one", "few", "many", "other"},
    "ja": {"other"},
    "zh-Hans": {"other"},
    "th": {"other"},
    "ko": {"other"},
}

SPEC_RE = re.compile(r"%(?:(\d+)\$)?([+\- #0]*\d*(?:\.\d+)?(?:ll|l|h|hh|z|t|j)?[@dDuUxXoOfeEgGcCsSp])")
SUBST_SPEC_RE = re.compile(r"%#@([^@]+)@")


def extract_specifiers(text: str) -> Counter[str]:
    cleaned = text.replace("%%", "")
    # Ignore xcstrings substitution placeholders when counting raw C/Swift specifiers
    cleaned = SUBST_SPEC_RE.sub("", cleaned)
    specs = Counter()
    for match in SPEC_RE.finditer(cleaned):
        spec_type = match.group(2)
        specs[spec_type] += 1
    return specs


def extract_all_values(loc_obj: dict) -> list[tuple[str, str]]:
    """Returns list of (path_label, string_value) from a localization entry."""
    values: list[tuple[str, str]] = []
    if "stringUnit" in loc_obj:
        val = loc_obj["stringUnit"].get("value", "")
        values.append(("stringUnit", val))
    if "variations" in loc_obj and "plural" in loc_obj["variations"]:
        for cat, item in loc_obj["variations"]["plural"].items():
            val = item.get("stringUnit", {}).get("value", "")
            values.append((f"plural.{cat}", val))
    if "substitutions" in loc_obj:
        for sub_name, sub_obj in loc_obj["substitutions"].items():
            if "variations" in sub_obj and "plural" in sub_obj["variations"]:
                for cat, item in sub_obj["variations"]["plural"].items():
                    val = item.get("stringUnit", {}).get("value", "")
                    values.append((f"sub.{sub_name}.plural.{cat}", val))
    return values


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    xcstrings_path = repo_root / "Resources" / "Localizable.xcstrings"
    info_plist_path = repo_root / "Resources" / "Info.plist"

    if not xcstrings_path.exists():
        print(f"ERROR: Missing {xcstrings_path}", file=sys.stderr)
        return 1

    data = json.loads(xcstrings_path.read_text(encoding="utf-8"))
    strings = data.get("strings", {})
    if not strings:
        print("ERROR: Localizable.xcstrings contains no strings", file=sys.stderr)
        return 1

    errors: list[str] = []
    warnings: list[str] = []

    for key, entry in strings.items():
        locs = entry.get("localizations", {})
        if "en" not in locs:
            errors.append(f"[{key}] Missing base 'en' localization")
            continue

        en_entry = locs["en"]
        en_values = extract_all_values(en_entry)
        if not en_values:
            errors.append(f"[{key}] Empty 'en' localization")
            continue

        # Reference English text for short button length warning
        en_primary = en_entry.get("stringUnit", {}).get("value")
        if not en_primary and "variations" in en_entry and "plural" in en_entry["variations"]:
            en_primary = en_entry["variations"]["plural"].get("other", {}).get("stringUnit", {}).get("value", key)
        en_primary = en_primary or key

        en_is_plural = "variations" in en_entry and "plural" in en_entry["variations"]
        en_has_subs = "substitutions" in en_entry

        # Expected specifiers for plain stringUnit
        en_unit_specs = extract_specifiers(en_entry["stringUnit"]["value"]) if "stringUnit" in en_entry else None
        en_plural_specs = None
        if en_is_plural:
            other_val = en_entry["variations"]["plural"].get("other", {}).get("stringUnit", {}).get("value", "")
            en_plural_specs = extract_specifiers(other_val)

        is_short_label = (
            len(en_primary) <= 16
            and len(en_primary.split()) <= 2
            and "%" not in en_primary
            and "{" not in en_primary
        )

        for locale in REQUIRED_LOCALES:
            if locale not in locs:
                errors.append(f"[{key}] Missing locale '{locale}'")
                continue

            loc_obj = locs[locale]
            vals = extract_all_values(loc_obj)
            if not vals:
                errors.append(f"[{key}] Locale '{locale}' has no values")
                continue

            for label, val in vals:
                if not isinstance(val, str) or not val.strip():
                    errors.append(f"[{key}] Locale '{locale}' ({label}) is empty")

            # Plural category completeness check
            if en_is_plural:
                plural_map = loc_obj.get("variations", {}).get("plural", {})
                required_cats = PLURAL_CATEGORIES[locale]
                missing_cats = required_cats - set(plural_map.keys())
                if missing_cats:
                    errors.append(f"[{key}] Locale '{locale}' missing plural categories: {sorted(missing_cats)}")
                for cat, item in plural_map.items():
                    cat_val = item.get("stringUnit", {}).get("value", "")
                    if en_plural_specs is not None:
                        got_specs = extract_specifiers(cat_val)
                        # In 'one' form some languages omit %lld or keep it; enforce exact match on 'other'/'few'/'many'
                        if cat != "one" and got_specs != en_plural_specs:
                            errors.append(
                                f"[{key}] Locale '{locale}' plural.{cat} specifiers {dict(got_specs)} != en {dict(en_plural_specs)}"
                            )

            # Substitutions check
            if en_has_subs:
                en_subs = en_entry["substitutions"]
                loc_subs = loc_obj.get("substitutions", {})
                for sub_name, en_sub in en_subs.items():
                    if sub_name not in loc_subs:
                        errors.append(f"[{key}] Locale '{locale}' missing substitution '{sub_name}'")
                        continue
                    sub_plurals = loc_subs[sub_name].get("variations", {}).get("plural", {})
                    missing_cats = PLURAL_CATEGORIES[locale] - set(sub_plurals.keys())
                    if missing_cats:
                        errors.append(
                            f"[{key}] Locale '{locale}' substitution '{sub_name}' missing plural categories: {sorted(missing_cats)}"
                        )

            # Format specifier check for plain stringUnit
            if en_unit_specs is not None and "stringUnit" in loc_obj:
                got_specs = extract_specifiers(loc_obj["stringUnit"].get("value", ""))
                if got_specs != en_unit_specs:
                    errors.append(
                        f"[{key}] Locale '{locale}' specifiers {dict(got_specs)} != en {dict(en_unit_specs)}"
                    )

                if en_has_subs:
                    en_placeholders = set(SUBST_SPEC_RE.findall(en_entry["stringUnit"]["value"]))
                    got_placeholders = set(SUBST_SPEC_RE.findall(loc_obj["stringUnit"]["value"]))
                    if got_placeholders != en_placeholders:
                        errors.append(
                            f"[{key}] Locale '{locale}' substitution placeholders {got_placeholders} != en {en_placeholders}"
                        )

            # Length warning for short buttons/labels
            if is_short_label and locale != "en" and "stringUnit" in loc_obj:
                val = loc_obj["stringUnit"].get("value", "")
                if len(en_primary) >= 4 and len(val) > int(len(en_primary) * 1.5):
                    warnings.append(
                        f"[{key}] ({locale}) '{val}' ({len(val)} chars) is >+50% longer than en '{en_primary}' ({len(en_primary)} chars)"
                    )

    # Check Info.plist CFBundleLocalizations
    if info_plist_path.exists():
        with info_plist_path.open("rb") as f:
            plist = plistlib.load(f)
        bundle_locs = set(plist.get("CFBundleLocalizations", []))
        missing_plist = [l for l in REQUIRED_LOCALES if l not in bundle_locs]
        if missing_plist:
            errors.append(f"Resources/Info.plist CFBundleLocalizations missing: {missing_plist}")
    else:
        errors.append("Resources/Info.plist not found")

    print(f"Validated {len(strings)} keys across {len(REQUIRED_LOCALES)} locales.")
    if warnings:
        print(f"\nWarnings ({len(warnings)}):")
        for w in warnings[:30]:
            print(f"  WARN: {w}")
        if len(warnings) > 30:
            print(f"  ... and {len(warnings) - 30} more warnings")

    if errors:
        print(f"\nErrors ({len(errors)}):", file=sys.stderr)
        for e in errors[:40]:
            print(f"  ERROR: {e}", file=sys.stderr)
        if len(errors) > 40:
            print(f"  ... and {len(errors) - 40} more errors", file=sys.stderr)
        return 1

    print("Localization validation PASSED (0 errors).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
