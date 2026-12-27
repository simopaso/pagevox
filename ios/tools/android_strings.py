"""Turns the Android app's string resources into the iPhone app's.

The Android app is translated into English, Finnish, Swedish, German and French
(app/src/main/res/values*/strings.xml). The iPhone app uses the same names as
keys, so both apps say the same thing in every language, and a fixed
translation on Android is fixed on iPhone at the next build. Writes
ios/PageVox/<lang>.lproj/Localizable.strings, which are generated (not in git):
the build runs this before generating the Xcode project.

Strings only the iPhone app has are in ios/PageVox/<lang>.lproj/iOS.strings,
written by hand.

Run from the repository root:  python ios/tools/android_strings.py
"""
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RES = ROOT / "app" / "src" / "main" / "res"
OUT = ROOT / "ios" / "PageVox"
LANGUAGES = {"values": "en", "values-fi": "fi", "values-sv": "sv", "values-de": "de", "values-fr": "fr"}


def android_text(element):
    """The string as Android shows it: resource escapes undone."""
    raw = "".join(element.itertext())
    # Android collapses unquoted whitespace runs; the strings here have none
    # that matter, but a wrapped resource would otherwise keep its newline.
    raw = re.sub(r"\s*\n\s*", " ", raw)
    out, i = [], 0
    while i < len(raw):
        c = raw[i]
        if c == "\\" and i + 1 < len(raw):
            nxt = raw[i + 1]
            out.append({"n": "\n", "t": "\t"}.get(nxt, nxt))
            i += 2
            continue
        if c == '"':  # Android's quoting marks, not text
            i += 1
            continue
        out.append(c)
        i += 1
    return "".join(out)


def ios_format(text):
    """Java format specifiers as Foundation's: %s is an object there."""
    text = re.sub(r"%(\d+\$)?s", lambda m: "%" + (m.group(1) or "") + "@", text)
    return text


def strings_literal(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def read(folder):
    path = RES / folder / "strings.xml"
    if not path.exists():
        sys.exit(f"missing {path}")
    return {s.get("name"): ios_format(android_text(s)) for s in ET.parse(path).getroot().iter("string")}


def main():
    english = read("values")
    for folder, lang in LANGUAGES.items():
        # Untranslatable strings (translatable="false") are only in values/; iOS
        # shows a missing key as the key itself rather than falling back to
        # English, so every language gets the full set.
        table = dict(english)
        table.update(read(folder))
        lines = ["/* Generated from app/src/main/res/" + folder
                 + "/strings.xml by ios/tools/android_strings.py. Do not edit. */", ""]
        for name, text in table.items():
            lines.append(f"{strings_literal(name)} = {strings_literal(text)};")
        target = OUT / f"{lang}.lproj"
        target.mkdir(parents=True, exist_ok=True)
        (target / "Localizable.strings").write_text("\n".join(lines) + "\n", encoding="utf-8")
        print(f"{lang}: {len(lines) - 2} strings")


if __name__ == "__main__":
    main()
