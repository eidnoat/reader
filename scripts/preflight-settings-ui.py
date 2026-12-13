#!/usr/bin/env python3
"""Local pre-flight for the reader settings UI.

Catches the failure classes that CI has actually rejected, so they are not
discovered 8 minutes later in a remote build:
  * strings.xml not well-formed (raw &, unescaped <)
  * Kotlin @Composable functions missing @Composable (the restored-tab bug)
  * unbalanced braces/parens after scripted edits
  * named arguments the callee does not declare (the txtEncoding bug)
  * R.string / L10n keys that no locale defines
  * en/zh locale drift
Not a compiler; it is the cheap gate before pushing.
"""
import os
import re
import sys
import xml.dom.minidom as minidom

# Both panels follow the same conventions, so both get the same checks.
KT_FILES = [
    "android/app/src/main/java/com/eidnoat/reader/ui/reader/ReaderSettingsPanel.kt",
    "android/app/src/main/java/com/eidnoat/reader/tts/TtsPanel.kt",
    "android/app/src/main/java/com/eidnoat/reader/ui/settings/TranslationSettingsScreen.kt",
]
KT = KT_FILES[0]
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
    for path in KT_FILES:
        _check_kotlin_file(path)


def _check_kotlin_file(KT):
    src = open(KT, encoding="utf-8").read()
    lines = src.split("\n")

    for i, line in enumerate(lines):
        m = re.match(r"^(private )?fun (\w+)\(", line)
        if not m:
            continue
        name = m.group(2)

        # Annotations attach to a fun only if they sit immediately above it,
        # separated by nothing but blank lines and other annotations.
        annotated = False
        k = i - 1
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

        # Extract the body by brace depth, so an expression-bodied fun (no braces)
        # cannot bleed into whatever follows it.
        # Find the end of the signature: a multi-line parameter list opens on the
        # fun line and closes on a later one, so decide by where "{" or "=" lands,
        # not by whether the first line contains a brace.
        sig_end = i
        while (
            sig_end < len(lines) - 1
            and "{" not in lines[sig_end]
            and not lines[sig_end].rstrip().endswith("=")
        ):
            sig_end += 1

        j = sig_end
        if "{" in lines[sig_end]:
            depth, started, body_lines = 0, False, []
            while j < len(lines):
                body_lines.append(lines[j])
                depth += lines[j].count("{") - lines[j].count("}")
                if "{" in lines[j]:
                    started = True
                if started and depth == 0:
                    break
                j += 1
        else:
            # Expression body: indented continuation lines only.
            body_lines = list(lines[i:sig_end + 1])
            j = sig_end + 1
            while j < len(lines) and lines[j].strip() and lines[j].startswith((" ", "\t")):
                body_lines.append(lines[j])
                j += 1
        text = "\n".join(body_lines)

        uses = (
            re.search(
                r"\b(Text|Column|Row|FlowRow|TextButton|Button|Icon|IconButton|"
                r"Switch|Slider|FilterChip|HorizontalDivider|OutlinedTextField|"
                r"AlertDialog|TabRow|Tab|Surface|Spacer|Box)\s*\(",
                text,
            )
            or "stringResource(" in text
            or "MaterialTheme." in text
        )
        if uses and not annotated:
            fail(f"{KT}:{i+1}: @Composable missing on {name}()")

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



def _signatures(src):
    """Map fun name -> set of declared parameter names.

    Parens are matched by counting, because types like ((S) -> S) -> Unit
    cannot be captured by a regex.
    """
    sigs = {}
    for m in re.finditer(r"private fun (\w+)\(", src):
        name = m.group(1)
        i = m.end()
        depth, start = 1, i
        while i < len(src) and depth:
            if src[i] == "(":
                depth += 1
            elif src[i] == ")":
                depth -= 1
            i += 1
        params = src[start:i - 1]
        sigs[name] = set(re.findall(r"(\w+)\s*:", params))
    return sigs


def _call_args(src, start):
    """Return the text of a call's argument list starting just after '('."""
    depth, i = 1, start
    while i < len(src) and depth:
        if src[i] == "(":
            depth += 1
        elif src[i] == ")":
            depth -= 1
        i += 1
    return src[start:i - 1]


def _top_level_named_args(args):
    """Named args assigned at nesting depth 0 of an argument list."""
    out, depth, buf = [], 0, ""
    for ch in args:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        if ch == "," and depth == 0:
            m = re.match(r"\s*(\w+)\s*=", buf)
            if m:
                out.append(m.group(1))
            buf = ""
        else:
            buf += ch
    m = re.match(r"\s*(\w+)\s*=", buf)
    if m:
        out.append(m.group(1))
    return out


def check_named_args():
    """Named arguments must exist on the callee's signature.

    The tab merge passed txtEncoding= to a ReadingTab that no longer declared
    it; braces balanced and every key resolved, so only the compiler caught it.
    """
    for path in KT_FILES:
        if not os.path.exists(path):
            continue
        _check_named_args_file(path)


def _check_named_args_file(KT):
    src = strip_kotlin(open(KT, encoding="utf-8").read())
    sigs = _signatures(src)

    for name, known in sigs.items():
        if not known:
            continue
        for m in re.finditer(r"\b%s\(" % re.escape(name), src):
            args = _call_args(src, m.end())
            if "=" not in args:
                continue
            for arg in _top_level_named_args(args):
                if arg not in known:
                    fail(
                        "%s(): named argument '%s' is not in the signature (%s)"
                        % (name, arg, ", ".join(sorted(known)))
                    )


def check_undefined_helpers():
    """Calls to local functions must have a definition.

    Deleting LabeledSlider took its neighbouring helper with it while leaving
    two call sites, which only compileKotlin caught. Every bare identifier
    invoked as foo( must resolve to a fun in the file, an import, or a known
    Compose/stdlib name.
    """
    if not os.path.exists(KT):
        return
    src = strip_kotlin(open(KT, encoding="utf-8").read())

    defined = set(re.findall(r"\bfun\s+(?:<[^>]*>\s*)?(\w+)\s*\(", src))
    defined |= set(re.findall(r"\bval\s+(\w+)\s*:\s*[^=]+=\s*\{", src))
    defined |= set(re.findall(r"\bval\s+(\w+)\s*=\s*\{", src))

    imported = set(re.findall(r"^import\s+[\w.]*?\.(\w+)$", src, flags=re.M))

    # Parameters typed as function references: name: (T) -> U, or a val holding one.
    params = set(
        re.findall(r"\b(\w+)\s*:\s*\([^)]*\)\s*->", src)
    )
    params |= set(re.findall(r"\b(\w+)\s*:\s*@Composable\s", src))
    params |= set(re.findall(r"\b(\w+)\s*:\s*\([^)]*\)\s*->\s*Unit", src))
    # Lambdas declared with val
    params |= set(re.findall(r"\bval\s+(\w+)\s*=\s*\{", src))
    # Named lambda params such as content: @Composable ColumnScope.() -> Unit
    params |= set(re.findall(r"\b(\w+)\s*:\s*@Composable[^,)]*", src))

    # Keywords and constructors that are never defined locally.
    builtin = {
        "if", "for", "when", "while", "return", "catch", "switch", "synchronized",
        "require", "check", "error", "println", "print", "listOf", "setOf", "mapOf",
        "arrayOf", "mutableListOf", "mutableStateOf", "remember", "rememberSaveable",
        "rememberCoroutineScope", "rememberUpdatedState", "rememberScrollState",
        "rememberLazyListState", "rememberModalBottomSheetState", "rememberLauncherForActivityResult",
        "stringResource", "pluralStringResource", "fontResource", "dimensionResource",
        "roundToInt", "toFloat", "toString", "toDouble", "toInt", "coerceIn", "coerceAtLeast",
        "coerceAtMost", "format", "let", "also", "apply", "run", "with", "takeIf", "takeUnless",
        "it", "launch", "async", "withContext", "surface", "SemanticsPropertyKey", "HashSet",
        "String", "Int", "Float", "Double", "Boolean", "List", "Map", "Set", "Pair", "Triple",
        "Exception", "IllegalStateException", "IllegalArgumentException", "requireNotNull",
        "checkNotNull", "buildString", "append", "mutableIntStateOf", "mutableStateListOf",
        "rememberSaveable", "derivedStateOf", "collectAsState", "collectAsStateWithLifecycle",
    }

    for m in re.finditer(r"(?<![.\w])([a-z]\w*)\s*\(", src):
        name = m.group(1)
        if name in defined or name in imported or name in builtin or name in params:
            continue
        line = src[:m.start()].count("\n") + 1
        fail(f"{KT}:{line}: call to undefined '{name}()'")


COMPOSE_NAMES = {
    # layout / widgets
    "Box", "Column", "Row", "Spacer", "FlowRow", "LazyColumn", "LazyRow", "Surface",
    "Text", "Icon", "Button", "TextButton", "IconButton", "FilledTonalButton",
    "OutlinedButton", "Switch", "Slider", "RadioButton", "FilterChip", "Checkbox",
    "OutlinedTextField", "AlertDialog", "ModalBottomSheet", "HorizontalDivider",
    # shapes / drawing
    "CircleShape", "RoundedCornerShape",
    # text
    "TextAlign", "TextOverflow", "FontWeight", "Locale",
    # icons used with Expand
    "ExpandLess", "ExpandMore",
    # runtime
    "rememberSaveable", "mutableStateOf", "mutableIntStateOf", "remember",
    # layout modifiers
    "widthIn", "heightIn", "fillMaxWidth", "size", "padding",
    # misc
    "background", "clip", "clickable",
}


def check_missing_imports():
    """Identifiers used in the file must be imported.

    The TTS refactor used Box, Locale, ExpandLess and ExpandMore without adding
    their imports; pre-flight passed and compileKotlin failed on four errors.
    """
    for path in KT_FILES:
        if not os.path.exists(path):
            continue
        src = open(path, encoding="utf-8").read()
        body = strip_kotlin(src)
        imported = set(re.findall(r"^import\s+[\w.]*?\.(\w+)$", src, flags=re.M))
        # Local declarations never need importing.
        local = set(re.findall(r"\b(?:fun|val|var|class|object)\s+(\w+)", body))
        local |= set(re.findall(r"\bfun\s+`?(\w+)`?\s*\(", body))
        # A package-import of the parent gives access too (e.g. layout.*).
        wildcard = set(re.findall(r"^import\s+([\w.]+)\.\*$", src, flags=re.M))

        for name in COMPOSE_NAMES:
            if not re.search(r"(?<![.\w])%s\b" % re.escape(name), body):
                continue
            if name in imported or name in local:
                continue
            # Layout modifiers arrive via androidx.compose.foundation.layout.*? No
            # wildcards are used here, but keep them meaningful if added.
            if any(name in w for w in wildcard):
                continue
            fail(f"{path}: uses '{name}' but never imports it")


# The panels these checks were written for, plus every shared component they use: an
# earlier edit broke DisclosureRow's init only because it sat outside this list.
SWIFT_FILES = [
    "apple/Shared/Reader/ReaderSettingsView.swift",
    "apple/Shared/TTS/TtsPanelView.swift",
    "apple/Shared/Settings/WebDavSyncView.swift",
    "apple/Shared/Settings/TranslationSettingsView.swift",
]
for _root, _dirs, _files in os.walk("apple/Shared/Components"):
    for _name in sorted(_files):
        if _name.endswith(".swift"):
            SWIFT_FILES.append(os.path.join(_root, _name))

# Attributes that cannot appear twice on one declaration.
UNIQUE_ATTRS = ("@ViewBuilder", "@Composable", "@MainActor", "@escaping")


def check_attribute_adjacency():
    """A declaration attribute must not be separated from its declaration by comments.

    Twice now, inserting properties above a function stranded its `@ViewBuilder` above
    the new code, which the compiler reported as an opaque return type with no return
    statement. Attributes attach to the next declaration, so a comment in between means
    the attribute was left behind.
    """
    decl_starts = ("func ", "var ", "let ", "struct ", "class ", "enum ", "private ",
                   "public ", "internal ", "static ", "case ")
    for path in SWIFT_FILES:
        if not os.path.exists(path):
            continue
        lines = open(path, encoding="utf-8").read().split("\n")
        for i, line in enumerate(lines):
            stripped = line.strip()
            if not stripped.startswith("@"):
                continue
            # "@ViewBuilder let foo" style attributes on a member are not declarations.
            if " " in stripped and not stripped.split(" ", 1)[1].startswith("@"):
                continue
            j = i + 1
            saw_comment = False
            while j < len(lines):
                t = lines[j].strip()
                if t == "" or t.startswith("@"):
                    j += 1
                    continue
                if t.startswith("//") or t.startswith("/*") or t.startswith("*"):
                    saw_comment = True
                    j += 1
                    continue
                break
            if j >= len(lines):
                continue
            nxt = lines[j].strip()
            if saw_comment and any(nxt.startswith(k) for k in decl_starts):
                fail(f"{path}:{i+1}: '{stripped}' is separated from its declaration by a comment")


def check_swift_view_init_assignments():
    """Every stored property a view declares must be assigned in its init.

    A scripted edit added `systemImage` to DisclosureRow's body and to its callers but
    the init update did not land, which only the compiler caught. This walks the
    struct's stored `let`/`var` properties and checks each one is either assigned in the
    memberwise init body or is a @State/@Binding/@Environment style one, which are
    initialised by the wrapper itself.
    """
    import re as _re
    wrapper_prefixes = ("@State", "@Binding", "@Environment", "@ObservedObject",
                        "@StateObject", "@FocusState", "@Namespace")
    for path in SWIFT_FILES:
        if not os.path.exists(path):
            continue
        src = open(path, encoding="utf-8").read()
        for struct_match in _re.finditer(r"\bstruct\s+(\w+)[^{]*\{", src):
            name = struct_match.group(1)
            body_start = struct_match.end()
            depth = 1
            i = body_start
            while i < len(src) and depth:
                if src[i] == "{":
                    depth += 1
                elif src[i] == "}":
                    depth -= 1
                i += 1
            body = src[body_start:i]
            init_match = _re.search(r"\n    init\s*\(", body)
            if not init_match:
                continue
            stored = []
            for line in body[: init_match.start()].split("\n"):
                t = line.strip()
                if t.startswith(wrapper_prefixes):
                    continue
                m = _re.match(r"(?:let|var)\s+(\w+)\s*:", t)
                if m:
                    stored.append(m.group(1))
            init_block = body[init_match.start():]
            # Only the init's own body counts; parameter declarations share the same
            # names and would otherwise look like assignments.
            brace = init_block.find("{")
            if brace < 0:
                continue
            depth = 0
            end = brace
            for idx in range(brace, len(init_block)):
                if init_block[idx] == "{":
                    depth += 1
                elif init_block[idx] == "}":
                    depth -= 1
                    if depth == 0:
                        end = idx
                        break
            init_body = init_block[brace + 1:end]
            for prop in stored:
                pattern = r"(?:\bself\._?|\b_)" + prop + r"\s*="
                if not _re.search(pattern, init_body):
                    fail(f"{path}: struct {name} declares '{prop}' but its init never assigns it")


def check_no_native_disclosure_group():
    """Panels must use DisclosureRow, not the native DisclosureGroup.

    On macOS a DisclosureGroup only responds to its chevron, so tapping the label did
    nothing, and the behaviour differs from platform to platform. This regressed once
    already because each panel drew its own fold; fail loudly if one comes back.
    """
    allowed = {"apple/Shared/Components/DisclosureRow.swift"}
    for root, _dirs, files in os.walk("apple"):
        for name in files:
            if not name.endswith(".swift"):
                continue
            path = os.path.join(root, name)
            if path in allowed:
                continue
            try:
                text = open(path, encoding="utf-8").read()
            except OSError:
                continue
            for i, line in enumerate(text.split("\n"), 1):
                stripped = line.strip()
                if stripped.startswith("//"):
                    continue
                if "DisclosureGroup(" in stripped and "isExpanded" in stripped:
                    fail(f"{path}:{i}: use DisclosureRow, not DisclosureGroup")


def check_swift_balance():
    """Every Swift file in scope must have balanced braces and parentheses.

    A scripted edit dropped the closing brace of a ScrollView, which still parsed
    as valid-looking text and only the compiler would have caught. Strings,
    line comments and block comments are skipped so punctuation inside them does
    not skew the count.
    """
    for path in SWIFT_FILES:
        if not os.path.exists(path):
            continue
        src = open(path, encoding="utf-8").read()
        kept = []
        i, n = 0, len(src)
        in_str = in_line = in_block = False
        while i < n:
            if in_block:
                if src.startswith("*/", i):
                    in_block = False
                    i += 2
                    continue
                i += 1
                continue
            if in_line:
                if src[i] == "\n":
                    in_line = False
                i += 1
                continue
            if in_str:
                if src[i] == "\\":
                    i += 2
                    continue
                if src[i] == '"':
                    in_str = False
                i += 1
                continue
            if src.startswith("//", i):
                in_line = True
                i += 2
                continue
            if src.startswith("/*", i):
                in_block = True
                i += 2
                continue
            if src[i] == '"':
                in_str = True
                i += 1
                continue
            kept.append(src[i])
            i += 1
        body = "".join(kept)
        for open_ch, close_ch, label in (("{", "}", "braces"), ("(", ")", "parentheses")):
            delta = body.count(open_ch) - body.count(close_ch)
            if delta != 0:
                fail(f"{path}: unbalanced {label} ({delta:+d})")

def check_swift_attributes():
    """A declaration may carry only one of a unique attribute.

    Scripted edits left "@ViewBuilder" twice on readingSections, which only the
    macOS compiler caught: "only one result builder attribute can be attached
    to a declaration".
    """
    for path in SWIFT_FILES:
        if not os.path.exists(path):
            continue
        lines = open(path, encoding="utf-8").read().split("\n")
        for i, line in enumerate(lines):
            if line.strip() not in UNIQUE_ATTRS:
                continue
            # Collect the contiguous run of attributes/comments this line sits in,
            # using absolute 1-based line numbers.
            lo = hi = i
            while lo - 1 >= 0:
                t = lines[lo - 1].strip()
                if t in UNIQUE_ATTRS or t == "" or t.startswith("//"):
                    lo -= 1
                else:
                    break
            while hi + 1 < len(lines):
                t = lines[hi + 1].strip()
                if t in UNIQUE_ATTRS or t == "" or t.startswith("//"):
                    hi += 1
                else:
                    break
            hits = [j + 1 for j in range(lo, hi + 1) if lines[j].strip() == line.strip()]
            if len(hits) > 1 and hits[0] == i + 1:
                fail(
                    f"{path}:{i+1}: '{line.strip()}' also appears at line {hits[1]}"
                )


if __name__ == "__main__":
    check_xml()
    check_kotlin()
    check_keys()
    check_named_args()
    check_undefined_helpers()
    check_missing_imports()
    check_attribute_adjacency()
    check_swift_view_init_assignments()
    check_no_native_disclosure_group()
    check_swift_balance()
    check_swift_attributes()
    if failures:
        print("PRE-FLIGHT FAILED")
        for f in failures:
            print("  -", f)
        sys.exit(1)
    print("pre-flight ok")
