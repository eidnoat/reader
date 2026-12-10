#!/usr/bin/env python3
"""Local pre-flight for the reader settings UI.

Catches the failure classes that CI has actually rejected, so they are not
discovered 8 minutes later in a remote build:
  * strings.xml not well-formed (raw &, unescaped <)
  * Kotlin @Composable functions missing @Composable (the restored-tab bug)
  * unbalanced braces/parens after scripted edits
  * R.string / L10n keys that no locale defines
  * en/zh locale drift
Not a compiler; it is the cheap gate before pushing.
"""
import re
import sys
import xml.dom.minidom as minidom

KT = "android/app/src/main/java/com/eidnoat/reader/ui/reader/ReaderSettingsPanel.kt"
AND_XML = ["android/app/src/main/res/values/strings.xml",
           "android/app/src/main/res/values-zh/strings.xml"]
APPLE_STRINGS = ["apple/Shared/Resources/en.lproj/Localizable.strings",
                 "apple/Shared/Resources/zh-Hans.lproj/Localizable.strings"]

failures = []


def fail(msg):
    failures.append(msg)


def check_xml():
    for path in AND_XML:
        try:
            minidom.parse(path)
        except Exception as exc:  # noqa: BLE001
            fail(f"{path}: malformed XML -> {exc}")


def strip_kotlin(src):
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
    src = re.sub(r"//[^\n]*", "", src)
    return re.sub(r'"(\\.|[^"\\])*"', '""', src)


def check_kotlin():
    lines = open(KT, encoding="utf-8").read().split("\n")
    for i, line in enumerate(lines):
        m = re.match(r"^(private )?fun (\w+)\(", line)
        if not m:
            continue
        annotated = False
        k = i - 1
        # Walk up over annotations; blank lines between the annotation block and
        # `fun` are legal, and stopping at the first blank line hid real misses.
        while k >= 0:
            stripped = lines[k].strip()
            if stripped == "":
                k -= 1
                continue
            if stripped.startswith("@"):
                if stripped == "@Composable":
                    annotated = True
                k -= 1
                continue
            break
        depth, j, started = 0, i, False
        body = []
        while j < len(lines):
            body.append(lines[j])
            depth += lines[j].count("{") - lines[j].count("}")
            if not started and "{" in lines[j]:
                started = True
            if started and depth == 0:
                break
            j += 1
        text = "\n".join(body)
        uses = (re.search(r"\b(Text|Column|Row|FlowRow|TextButton|Button|Icon|IconButton|"
                          r"Switch|Slider|FilterChip|HorizontalDivider|OutlinedTextField|"
                          r"AlertDialog|TabRow|Tab|Surface|Spacer|Box)\s*\(", text)
                or "stringResource(" in text or "MaterialTheme." in text)
        if uses and not annotated:
            fail(f"{KT}:{i+1}: @Composable missing on {m.group(2)}()")
    stripped = strip_kotlin("\n".join(lines))
    if stripped.count("{") != stripped.count("}"):
        fail(f"{KT}: unbalanced braces ({stripped.count('{')} vs {stripped.count('}')})")
    if stripped.count("(") != stripped.count(")"):
        fail(f"{KT}: unbalanced parens ({stripped.count('(')} vs {stripped.count(')')})")


def keys_xml(path):
    return set(re.findall(r'name="([a-z0-9_]+)"', open(path, encoding="utf-8").read()))


def keys_strings(path):
    return set(re.findall(r'^"([a-z0-9_]+)"\s*=', open(path, encoding="utf-8").read(), flags=re.M))


def check_keys():
    used_kt, used_sw, touched = set(), set(), set()

    def scan(root, exts, patterns):
        import os
        for dirpath, _, files in os.walk(root):
            for name in files:
                ext = name.rsplit(".", 1)[-1]
                if ext not in exts:
                    continue
                path = os.path.join(dirpath, name)
                text = open(path, encoding="utf-8", errors="ignore").read()
                touched.add(path)
                for pat in patterns:
                    yield from re.findall(pat, text)

    for key in scan("android/app/src/main", {"kt"}, [r"R\.string\.([a-z0-9_]+)"]):
        used_kt.add(key)
    for key in scan("apple", {"swift"}, [r'L10n\.string\("([a-z0-9_]+)"\)',
                                        r'L10n\.format\("([a-z0-9_]+)"']):
        used_sw.add(key)

    a_en, a_zh = keys_xml(AND_XML[0]), keys_xml(AND_XML[1])
    s_en, s_zh = keys_strings(APPLE_STRINGS[0]), keys_strings(APPLE_STRINGS[1])

    for missing in sorted(used_kt - a_en):
        fail(f"R.string.{missing} used in Kotlin but missing from values/strings.xml")
    for missing in sorted(used_kt - a_zh):
        fail(f"R.string.{missing} used in Kotlin but missing from values-zh/strings.xml")
    for missing in sorted(used_sw - s_en):
        fail(f"{missing} used in Swift but missing from en.lproj")
    for missing in sorted(used_sw - s_zh):
        fail(f"{missing} used in Swift but missing from zh-Hans.lproj")
    for drift in sorted(a_en ^ a_zh):
        fail(f"android locale drift: {drift}")
    for drift in sorted(s_en ^ s_zh):
        fail(f"apple locale drift: {drift}")

    # brand-new settings keys must exist on all four sides
    newer = {k for k in a_en if k.startswith(("settings_", "theme_", "custom_theme_"))}
    for key in sorted(newer):
        for name, have in (("zh", a_zh), ("en.lproj", s_en), ("zh-Hans", s_zh)):
            if key not in have:
                fail(f"{key} missing from {name}")


if __name__ == "__main__":
    check_xml()
    check_kotlin()
    check_keys()
    if failures:
        print("PRE-FLIGHT FAILED")
        for f in failures:
            print("  -", f)
        sys.exit(1)
    print("pre-flight ok")
