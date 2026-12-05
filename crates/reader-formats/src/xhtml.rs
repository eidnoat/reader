use chardetng::EncodingDetector;
use encoding_rs::{Encoding, GB18030, UTF_16BE, UTF_16LE, UTF_8};
use std::borrow::Cow;

#[derive(Clone, Copy, PartialEq, Eq)]
enum ParseContext {
    Html,
    Foreign(&'static str),
}

fn in_foreign(stack: &[ParseContext]) -> bool {
    matches!(stack.last(), Some(ParseContext::Foreign(_)))
}

fn is_ascii_tag_name_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b':' || b == b'_' || b == b'-'
}

fn is_html_void_element(tag_lower: &str) -> bool {
    matches!(
        tag_lower,
        "area"
            | "base"
            | "br"
            | "col"
            | "embed"
            | "hr"
            | "img"
            | "input"
            | "link"
            | "meta"
            | "param"
            | "source"
            | "track"
            | "wbr"
    )
}

fn is_html_raw_or_rcdata_element(tag_lower: &str) -> bool {
    matches!(
        tag_lower,
        "script"
            | "style"
            | "title"
            | "textarea"
            | "xmp"
            | "iframe"
            | "noembed"
            | "noframes"
            | "noscript"
    )
}

fn find_ascii_case_insensitive(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    if needle.is_empty() || haystack.len() < needle.len() {
        return None;
    }
    haystack
        .windows(needle.len())
        .position(|w| w.eq_ignore_ascii_case(needle))
}

fn extract_declared_encoding(bytes: &[u8]) -> Option<&'static Encoding> {
    let head = String::from_utf8_lossy(&bytes[..bytes.len().min(2048)]);
    let head_bytes = head.as_bytes();

    // 1. Check <?xml ... encoding="..."?>
    if let Some(xml_start) = find_ascii_case_insensitive(head_bytes, b"<?xml") {
        if let Some(rel_end) = head_bytes[xml_start..].windows(2).position(|w| w == b"?>") {
            let xml_pi = &head[xml_start..xml_start + rel_end];
            if let Some(enc) = find_attr_encoding(xml_pi, "encoding") {
                return Some(enc);
            }
        }
    }

    // 2. Check <meta ... charset="..."> or content="...; charset=..."
    let mut pos = 0;
    while let Some(rel) = find_ascii_case_insensitive(&head_bytes[pos..], b"<meta") {
        let start = pos + rel;
        let after = start + 5;
        if after < head_bytes.len()
            && !head_bytes[after].is_ascii_whitespace()
            && head_bytes[after] != b'>'
            && head_bytes[after] != b'/'
        {
            pos = after;
            continue;
        }
        let end = head_bytes[after..]
            .iter()
            .position(|&b| b == b'>')
            .map(|e| after + e)
            .unwrap_or(head_bytes.len());
        let meta_slice = &head[start..end];
        if let Some(enc) = find_attr_encoding(meta_slice, "charset") {
            return Some(enc);
        }
        pos = end.saturating_add(1).min(head_bytes.len());
    }

    None
}

fn find_attr_encoding(slice: &str, key: &str) -> Option<&'static Encoding> {
    let bytes = slice.as_bytes();
    let key_bytes = key.as_bytes();
    let mut i = 0;
    while let Some(rel) = find_ascii_case_insensitive(&bytes[i..], key_bytes) {
        let idx = i + rel;
        let boundary_ok = idx == 0
            || bytes[idx - 1].is_ascii_whitespace()
            || matches!(bytes[idx - 1], b';' | b'"' | b'\'');
        if !boundary_ok {
            i = idx + key_bytes.len();
            continue;
        }
        let mut j = idx + key_bytes.len();
        while j < bytes.len() && bytes[j].is_ascii_whitespace() {
            j += 1;
        }
        if j >= bytes.len() || bytes[j] != b'=' {
            i = idx + key_bytes.len();
            continue;
        }
        j += 1;
        while j < bytes.len() && bytes[j].is_ascii_whitespace() {
            j += 1;
        }
        if j >= bytes.len() {
            break;
        }
        let val = if bytes[j] == b'"' || bytes[j] == b'\'' {
            let quote = bytes[j];
            let v_start = j + 1;
            let v_end = bytes[v_start..]
                .iter()
                .position(|&b| b == quote)
                .map(|p| v_start + p)
                .unwrap_or(bytes.len());
            &slice[v_start..v_end]
        } else {
            let v_start = j;
            let mut v_end = j;
            while v_end < bytes.len()
                && !bytes[v_end].is_ascii_whitespace()
                && !matches!(bytes[v_end], b';' | b'"' | b'\'' | b'>' | b'/')
            {
                v_end += 1;
            }
            &slice[v_start..v_end]
        };
        if let Some(enc) = Encoding::for_label(val.trim().as_bytes()) {
            return Some(enc);
        }
        i = j;
    }
    None
}

/// Decodes raw XHTML/HTML bytes to a UTF-8 `String` without leading BOM.
///
/// Respects UTF-8 / UTF-16 BOMs, validates UTF-8 directly, and falls back to
/// XML/meta charset declarations and `chardetng` encoding detection for legacy encodings.
pub fn decode_xhtml_bytes(bytes: &[u8]) -> String {
    if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return String::from_utf8_lossy(&bytes[3..])
            .trim_start_matches('\u{FEFF}')
            .to_string();
    }
    if bytes.starts_with(&[0xFF, 0xFE]) {
        let (decoded, _) = UTF_16LE.decode_without_bom_handling(&bytes[2..]);
        return decoded.trim_start_matches('\u{FEFF}').to_string();
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        let (decoded, _) = UTF_16BE.decode_without_bom_handling(&bytes[2..]);
        return decoded.trim_start_matches('\u{FEFF}').to_string();
    }
    if let Ok(s) = std::str::from_utf8(bytes) {
        return s.trim_start_matches('\u{FEFF}').to_string();
    }

    let declared = extract_declared_encoding(bytes).filter(|&enc| enc != UTF_8);
    let enc = if let Some(enc) = declared {
        enc
    } else {
        let mut detector = EncodingDetector::new();
        detector.feed(bytes, true);
        let guessed = detector.guess(None, true);
        if guessed == UTF_8 {
            GB18030
        } else {
            guessed
        }
    };
    let (decoded, _, _) = enc.decode(bytes);
    decoded.trim_start_matches('\u{FEFF}').to_string()
}

fn push_escaped_html_text(out: &mut String, text: &str) {
    for ch in text.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            _ => out.push(ch),
        }
    }
}

fn unwrap_cdata_to_html_text(inner: &str) -> Cow<'_, str> {
    if !inner.contains("<![CDATA[") {
        return Cow::Borrowed(inner);
    }
    let mut out = String::with_capacity(inner.len());
    let mut rest = inner;
    while let Some(start) = rest.find("<![CDATA[") {
        out.push_str(&rest[..start]);
        let after = &rest[start + 9..];
        if let Some(end) = after.find("]]>") {
            push_escaped_html_text(&mut out, &after[..end]);
            rest = &after[end + 3..];
        } else {
            push_escaped_html_text(&mut out, after);
            rest = "";
            break;
        }
    }
    out.push_str(rest);
    Cow::Owned(out)
}

fn detect_xhtml_ns_prefix(attrs: &str) -> Option<String> {
    let bytes = attrs.as_bytes();
    let mut i = 0;
    while let Some(rel) = find_ascii_case_insensitive(&bytes[i..], b"xmlns:") {
        let idx = i + rel;
        let boundary_ok = idx == 0 || bytes[idx - 1].is_ascii_whitespace();
        if !boundary_ok {
            i = idx + 6;
            continue;
        }
        let p_start = idx + 6;
        let mut p_end = p_start;
        while p_end < bytes.len() && is_ascii_tag_name_byte(bytes[p_end]) && bytes[p_end] != b':' {
            p_end += 1;
        }
        if p_end == p_start {
            i = p_start;
            continue;
        }
        let mut j = p_end;
        while j < bytes.len() && bytes[j].is_ascii_whitespace() {
            j += 1;
        }
        if j >= bytes.len() || bytes[j] != b'=' {
            i = p_end;
            continue;
        }
        j += 1;
        while j < bytes.len() && bytes[j].is_ascii_whitespace() {
            j += 1;
        }
        if j < bytes.len() && (bytes[j] == b'"' || bytes[j] == b'\'') {
            let quote = bytes[j];
            let v_start = j + 1;
            if let Some(rel_end) = bytes[v_start..].iter().position(|&b| b == quote) {
                let uri = attrs[v_start..v_start + rel_end].trim();
                if uri.eq_ignore_ascii_case("http://www.w3.org/1999/xhtml") {
                    return Some(attrs[p_start..p_end].to_ascii_lowercase());
                }
                i = v_start + rel_end + 1;
                continue;
            }
        }
        i = p_end;
    }
    None
}

fn strip_xhtml_prefix<'a>(tag_name: &'a str, xhtml_prefix: Option<&str>) -> &'a str {
    if let Some(prefix) = xhtml_prefix {
        if let Some((head, tail)) = tag_name.split_once(':') {
            if head.eq_ignore_ascii_case(prefix) && !tail.is_empty() {
                return tail;
            }
        }
    }
    tag_name
}

fn rewrite_meta_charset(attrs: &str) -> Cow<'_, str> {
    let bytes = attrs.as_bytes();
    if find_ascii_case_insensitive(bytes, b"charset").is_none() {
        return Cow::Borrowed(attrs);
    }

    let mut out: Option<String> = None;
    let mut last_copied = 0usize;
    let mut i = 0usize;

    while let Some(rel) = find_ascii_case_insensitive(&bytes[i..], b"charset") {
        let idx = i + rel;
        let boundary_ok = idx == 0
            || bytes[idx - 1].is_ascii_whitespace()
            || matches!(bytes[idx - 1], b';' | b'"' | b'\'');
        if !boundary_ok {
            i = idx + 7;
            continue;
        }
        let mut j = idx + 7;
        while j < bytes.len() && bytes[j].is_ascii_whitespace() {
            j += 1;
        }
        if j >= bytes.len() || bytes[j] != b'=' {
            i = idx + 7;
            continue;
        }
        j += 1;
        while j < bytes.len() && bytes[j].is_ascii_whitespace() {
            j += 1;
        }
        if j >= bytes.len() {
            break;
        }

        let (v_start, v_end) = if bytes[j] == b'"' || bytes[j] == b'\'' {
            let quote = bytes[j];
            let s = j + 1;
            let e = bytes[s..]
                .iter()
                .position(|&b| b == quote)
                .map(|p| s + p)
                .unwrap_or(bytes.len());
            (s, e)
        } else {
            let s = j;
            let mut e = j;
            while e < bytes.len()
                && !bytes[e].is_ascii_whitespace()
                && !matches!(bytes[e], b';' | b'"' | b'\'' | b'/' | b'>')
            {
                e += 1;
            }
            (s, e)
        };

        let val = attrs[v_start..v_end].trim();
        if !val.is_empty()
            && !val.eq_ignore_ascii_case("utf-8")
            && !val.eq_ignore_ascii_case("utf8")
        {
            let buf = out.get_or_insert_with(|| String::with_capacity(attrs.len()));
            buf.push_str(&attrs[last_copied..v_start]);
            buf.push_str("utf-8");
            last_copied = v_end;
        }
        i = v_end.max(j + 1);
    }

    match out {
        Some(mut buf) => {
            buf.push_str(&attrs[last_copied..]);
            Cow::Owned(buf)
        }
        None => Cow::Borrowed(attrs),
    }
}

fn find_matching_raw_close(
    raw: &str,
    from: usize,
    tag_lower: &str,
    xhtml_prefix: Option<&str>,
) -> Option<(usize, usize)> {
    let bytes = raw.as_bytes();
    let n = bytes.len();
    let mut k = from;

    while k + 2 < n {
        if bytes[k] == b'<' && bytes[k + 1] == b'/' {
            let mut name_end = k + 2;
            while name_end < n && is_ascii_tag_name_byte(bytes[name_end]) {
                name_end += 1;
            }
            if name_end > k + 2 {
                let candidate = strip_xhtml_prefix(&raw[k + 2..name_end], xhtml_prefix);
                if candidate.eq_ignore_ascii_case(tag_lower) {
                    let mut close_end = name_end;
                    while close_end < n && bytes[close_end].is_ascii_whitespace() {
                        close_end += 1;
                    }
                    if close_end < n && bytes[close_end] == b'>' {
                        return Some((k, close_end + 1));
                    }
                }
            }
        }
        k += 1;
    }
    None
}

fn scan_doctype_end(bytes: &[u8], start: usize) -> Option<usize> {
    let n = bytes.len();
    let mut j = start;
    let mut quote: Option<u8> = None;
    let mut bracket_depth = 0usize;

    while j < n {
        let b = bytes[j];
        if let Some(q) = quote {
            if b == q {
                quote = None;
            }
            j += 1;
            continue;
        }
        if j + 3 < n
            && b == b'<'
            && bytes[j + 1] == b'!'
            && bytes[j + 2] == b'-'
            && bytes[j + 3] == b'-'
        {
            if let Some(rel) = bytes[j + 4..].windows(3).position(|w| w == b"-->") {
                j = j + 4 + rel + 3;
                continue;
            }
            return None;
        }
        match b {
            b'"' | b'\'' => quote = Some(b),
            b'[' => bracket_depth += 1,
            b']' => bracket_depth = bracket_depth.saturating_sub(1),
            b'>' if bracket_depth == 0 => return Some(j),
            _ => {}
        }
        j += 1;
    }
    None
}

fn scan_pi_end(bytes: &[u8], start: usize) -> Option<usize> {
    let n = bytes.len();
    let mut j = start;
    let mut quote: Option<u8> = None;
    while j + 1 < n {
        let b = bytes[j];
        if let Some(q) = quote {
            if b == q {
                quote = None;
            }
            j += 1;
            continue;
        }
        if b == b'"' || b == b'\'' {
            quote = Some(b);
            j += 1;
            continue;
        }
        if b == b'?' && bytes[j + 1] == b'>' {
            return Some(j + 2);
        }
        j += 1;
    }
    None
}

/// Normalizes raw XHTML/HTML bytes for HTML5 (`text/html`) parsing across all platforms.
pub fn normalize_xhtml_for_html5(raw_bytes: &[u8]) -> String {
    let decoded = decode_xhtml_bytes(raw_bytes);
    normalize_xhtml_str_for_html5(&decoded)
}

/// Normalizes an XHTML/HTML string for HTML5 (`text/html`) parsing.
///
/// Handles:
/// - Stripping `<?xml ...?>` declarations (preventing Quirks Mode)
/// - Normalizing legacy/DTD-subset `<!DOCTYPE ...>` to `<!DOCTYPE html>` (and inserting one when absent)
/// - Expanding non-void self-closing XHTML tags (`<title/>`, `<script .../>`, `<div/>`, etc.)
///   while preserving HTML void elements and `<svg>` / `<math>` foreign content (and expanding inside `<foreignObject>`)
/// - Unwrapping `<![CDATA[ ... ]]>` in `<style>`, `<script>`, `<title>`, `<textarea>`, and HTML bodies
/// - Stripping `xmlns:<prefix>="http://www.w3.org/1999/xhtml"` tag prefixes
/// - Rewriting non-UTF-8 `<meta charset=...>` declarations to `utf-8`
/// - Ensuring `<head></head>` exists before `<body>` when missing
pub fn normalize_xhtml_str_for_html5(raw: &str) -> String {
    let raw = raw.trim_start_matches('\u{FEFF}');
    let bytes = raw.as_bytes();
    let n = bytes.len();
    let mut out = String::with_capacity(n + 128);

    let mut i = 0usize;
    let mut mode_stack: Vec<ParseContext> = Vec::new();
    let mut xhtml_prefix: Option<String> = None;
    let mut has_doctype = false;
    let mut has_html_tag = false;
    let mut has_head_close = false;
    let mut first_body_pos: Option<usize> = None;

    while i < n {
        if bytes[i] != b'<' {
            let next_lt = bytes[i..]
                .iter()
                .position(|&b| b == b'<')
                .map(|p| i + p)
                .unwrap_or(n);
            out.push_str(&raw[i..next_lt]);
            i = next_lt;
            continue;
        }

        // 1. HTML comment <!-- ... -->
        if i + 3 < n && bytes[i + 1] == b'!' && bytes[i + 2] == b'-' && bytes[i + 3] == b'-' {
            if let Some(rel_end) = bytes[i + 4..].windows(3).position(|w| w == b"-->") {
                let end = i + 4 + rel_end + 3;
                out.push_str(&raw[i..end]);
                i = end;
                continue;
            }
            out.push_str(&raw[i..]);
            break;
        }

        // 2. CDATA <![CDATA[ ... ]]>
        if bytes[i..].starts_with(b"<![CDATA[") {
            let content_start = i + 9;
            if let Some(rel_end) = bytes[content_start..].windows(3).position(|w| w == b"]]>") {
                let content_end = content_start + rel_end;
                if in_foreign(&mode_stack) {
                    out.push_str(&raw[i..content_end + 3]);
                } else {
                    push_escaped_html_text(&mut out, &raw[content_start..content_end]);
                }
                i = content_end + 3;
                continue;
            }
            if in_foreign(&mode_stack) {
                out.push_str(&raw[i..]);
            } else {
                push_escaped_html_text(&mut out, &raw[content_start..]);
            }
            break;
        }

        // 3. DOCTYPE <!DOCTYPE ...>
        if i + 9 <= n
            && bytes[i..i + 9].eq_ignore_ascii_case(b"<!doctype")
            && (i + 9 == n || bytes[i + 9].is_ascii_whitespace() || bytes[i + 9] == b'>')
        {
            out.push_str("<!DOCTYPE html>");
            has_doctype = true;
            if let Some(end_gt) = scan_doctype_end(bytes, i + 9) {
                i = end_gt + 1;
                continue;
            }
            break;
        }

        // 4. XML declaration <?xml ...?> or processing instruction <?...?>
        if i + 1 < n && bytes[i + 1] == b'?' {
            let is_xml_decl = i + 5 <= n
                && bytes[i..i + 5].eq_ignore_ascii_case(b"<?xml")
                && (i + 5 == n || bytes[i + 5].is_ascii_whitespace() || bytes[i + 5] == b'?');
            if let Some(pi_end) = scan_pi_end(bytes, i + 2) {
                if is_xml_decl {
                    i = pi_end;
                    if bytes.get(i) == Some(&b'\r') && bytes.get(i + 1) == Some(&b'\n') {
                        i += 2;
                    } else if bytes.get(i) == Some(&b'\n') {
                        i += 1;
                    }
                } else {
                    out.push_str(&raw[i..pi_end]);
                    i = pi_end;
                }
                continue;
            }
            if !is_xml_decl {
                out.push_str(&raw[i..]);
            }
            break;
        }

        // 5. Other <!...> declarations
        if i + 1 < n && bytes[i + 1] == b'!' {
            let mut j = i + 2;
            let mut quote: Option<u8> = None;
            let mut end_gt = None;
            while j < n {
                let b = bytes[j];
                if let Some(q) = quote {
                    if b == q {
                        quote = None;
                    }
                } else if b == b'"' || b == b'\'' {
                    quote = Some(b);
                } else if b == b'>' {
                    end_gt = Some(j);
                    break;
                }
                j += 1;
            }
            if let Some(gt) = end_gt {
                out.push_str(&raw[i..=gt]);
                i = gt + 1;
                continue;
            }
            out.push_str(&raw[i..]);
            break;
        }

        // 6. Closing tag </...>
        if i + 1 < n && bytes[i + 1] == b'/' {
            let mut name_end = i + 2;
            while name_end < n && is_ascii_tag_name_byte(bytes[name_end]) {
                name_end += 1;
            }
            let Some(rel_gt) = bytes[name_end..].iter().position(|&b| b == b'>') else {
                out.push_str(&raw[i..]);
                break;
            };
            let close_idx = name_end + rel_gt;
            let raw_tag = &raw[i + 2..name_end];
            let norm_name = strip_xhtml_prefix(raw_tag, xhtml_prefix.as_deref());
            let tag_lower = norm_name.to_ascii_lowercase();

            if tag_lower == "svg" || tag_lower == "math" {
                if matches!(mode_stack.last(), Some(ParseContext::Foreign(k)) if *k == tag_lower) {
                    mode_stack.pop();
                }
            } else if tag_lower == "foreignobject"
                && matches!(mode_stack.last(), Some(ParseContext::Html))
            {
                mode_stack.pop();
            }

            if !in_foreign(&mode_stack) && tag_lower == "head" {
                has_head_close = true;
            }

            out.push_str("</");
            out.push_str(norm_name);
            out.push_str(&raw[name_end..=close_idx]);
            i = close_idx + 1;
            continue;
        }

        // 7. Opening tag <tagName ...>
        let mut name_end = i + 1;
        while name_end < n && is_ascii_tag_name_byte(bytes[name_end]) {
            name_end += 1;
        }
        if name_end == i + 1 {
            out.push('<');
            i += 1;
            continue;
        }

        let mut j = name_end;
        let mut quote: Option<u8> = None;
        let mut tag_end = None;
        while j < n {
            let b = bytes[j];
            if let Some(q) = quote {
                if b == q {
                    quote = None;
                }
            } else if b == b'"' || b == b'\'' {
                quote = Some(b);
            } else if b == b'>' {
                tag_end = Some(j);
                break;
            }
            j += 1;
        }
        let Some(tag_end) = tag_end else {
            out.push_str(&raw[i..]);
            break;
        };

        let raw_attrs = &raw[name_end..tag_end];
        if xhtml_prefix.is_none() {
            xhtml_prefix = detect_xhtml_ns_prefix(raw_attrs);
        }

        let raw_name = &raw[i + 1..name_end];
        let norm_name = strip_xhtml_prefix(raw_name, xhtml_prefix.as_deref());
        let tag_lower = norm_name.to_ascii_lowercase();

        if tag_lower == "html" {
            has_html_tag = true;
        }

        let foreign_now = in_foreign(&mode_stack);
        if !foreign_now && tag_lower == "body" && first_body_pos.is_none() {
            first_body_pos = Some(out.len());
        }

        let is_self_closing = tag_end > name_end
            && bytes[tag_end - 1] == b'/'
            && (tag_end - 1 == name_end
                || matches!(
                    bytes[tag_end - 2],
                    b' ' | b'\t' | b'\r' | b'\n' | b'"' | b'\''
                ));

        if is_self_closing {
            let attrs_without_slash = &raw[name_end..tag_end - 1];
            let rewritten_attrs: Cow<'_, str> = if !foreign_now && tag_lower == "meta" {
                rewrite_meta_charset(attrs_without_slash)
            } else {
                Cow::Borrowed(attrs_without_slash)
            };

            if !foreign_now && !is_html_void_element(&tag_lower) {
                if tag_lower == "head" {
                    has_head_close = true;
                }
                out.push('<');
                out.push_str(norm_name);
                out.push_str(&rewritten_attrs);
                out.push_str("></");
                out.push_str(norm_name);
                out.push('>');
            } else {
                out.push('<');
                out.push_str(norm_name);
                out.push_str(&rewritten_attrs);
                out.push_str("/>");
            }
            i = tag_end + 1;
            continue;
        }

        let rewritten_attrs: Cow<'_, str> = if !foreign_now && tag_lower == "meta" {
            rewrite_meta_charset(raw_attrs)
        } else {
            Cow::Borrowed(raw_attrs)
        };

        out.push('<');
        out.push_str(norm_name);
        out.push_str(&rewritten_attrs);
        out.push('>');
        i = tag_end + 1;

        if !foreign_now {
            if tag_lower == "svg" {
                mode_stack.push(ParseContext::Foreign("svg"));
            } else if tag_lower == "math" {
                mode_stack.push(ParseContext::Foreign("math"));
            } else if is_html_raw_or_rcdata_element(&tag_lower) {
                if let Some((close_start, close_end)) =
                    find_matching_raw_close(raw, i, &tag_lower, xhtml_prefix.as_deref())
                {
                    let inner = &raw[i..close_start];
                    match tag_lower.as_str() {
                        "script" | "style" => {
                            if inner.contains("<![CDATA[") {
                                let stripped = inner.replace("<![CDATA[", "").replace("]]>", "");
                                out.push_str(&stripped);
                            } else {
                                out.push_str(inner);
                            }
                        }
                        "title" | "textarea" => {
                            out.push_str(&unwrap_cdata_to_html_text(inner));
                        }
                        _ => out.push_str(inner),
                    }
                    if tag_lower == "head" {
                        has_head_close = true;
                    }
                    out.push_str("</");
                    out.push_str(norm_name);
                    out.push('>');
                    i = close_end;
                } else {
                    out.push_str(&raw[i..]);
                    break;
                }
            }
        } else if tag_lower == "foreignobject" {
            mode_stack.push(ParseContext::Html);
        }
    }

    if has_html_tag || first_body_pos.is_some() {
        if !has_head_close {
            if let Some(body_pos) = first_body_pos {
                out.insert_str(body_pos, "<head></head>");
            }
        }
        if !has_doctype {
            out.insert_str(0, "<!DOCTYPE html>\n");
        }
    }

    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expands_non_void_self_closing_tags_and_preserves_void_and_foreign_content() {
        let input = r#"<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <meta charset="UTF-8"/>
  <title/>
  <link href="../Styles/Style.css" rel="stylesheet"/>
  <script src="../../js/kobo.js" type="text/javascript"/>
</head>
<body>
  <div class="spacer"/>
  <p>Hello<br/>World</p>
  <a href=https://example.com/>External</a>
  <iframe src="embed.html"/>
  <noscript/>
  <svg viewBox="0 0 100 100">
    <image xlink:href="../Images/Cover.jpg"/>
    <foreignObject><div class="caption"/></foreignObject>
  </svg>
  <script>const x = "<div/>";</script>
</body>
</html>"#;
        let out = normalize_xhtml_str_for_html5(input);
        assert!(out.starts_with("<!DOCTYPE html>\n"));
        assert!(!out.contains("<?xml"));
        assert!(out.contains("<title></title>"));
        assert!(out.contains(r#"<script src="../../js/kobo.js" type="text/javascript"></script>"#));
        assert!(out.contains(r#"<div class="spacer"></div>"#));
        assert!(out.contains(r#"<iframe src="embed.html"></iframe>"#));
        assert!(out.contains("<noscript></noscript>"));
        assert!(out.contains(r#"<meta charset="UTF-8"/>"#));
        assert!(out.contains(r#"<link href="../Styles/Style.css" rel="stylesheet"/>"#));
        assert!(out.contains("<br/>"));
        assert!(out.contains(r#"<a href=https://example.com/>External</a>"#));
        assert!(out.contains(r#"<image xlink:href="../Images/Cover.jpg"/>"#));
        assert!(out.contains(r#"<foreignObject><div class="caption"></div></foreignObject>"#));
        assert!(out.contains(r#"const x = "<div/>";"#));
    }

    #[test]
    fn normalizes_doctype_with_internal_dtd_subset_and_strips_xml_prolog() {
        let input = r#"<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd" [
  <!ENTITY nbsp "&#160;">
  <!ENTITY mdash "&#8212;">
]>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>DTD</title></head><body><p>Hi</p></body></html>"#;
        let out = normalize_xhtml_str_for_html5(input);
        assert!(out.starts_with("<!DOCTYPE html>"));
        assert!(!out.contains("ENTITY"));
        assert!(!out.contains("]>"));
        assert!(!out.contains("<?xml"));
    }

    #[test]
    fn handles_cdata_in_style_script_title_body_and_svg() {
        let input = r#"<html><head>
<title><![CDATA[A & B <Title>]]></title>
<style><![CDATA[p { color: red; }]]></style>
<style type="text/css">/*<![CDATA[*/ body > p { margin: 0; } /*]]>*/</style>
<script>//<![CDATA[
const a = 1 < 2;
//]]></script>
</head><body>
<p>Text <![CDATA[1 < 2 & 3 > 0]]> end</p>
<svg><style><![CDATA[rect { fill: blue; }]]></style></svg>
</body></html>"#;
        let out = normalize_xhtml_str_for_html5(input);
        assert!(out.contains("<title>A &amp; B &lt;Title&gt;</title>"));
        assert!(out.contains("<style>p { color: red; }</style>"));
        assert!(out.contains("<style type=\"text/css\">/**/ body > p { margin: 0; } /**/</style>"));
        assert!(out.contains("<script>//\nconst a = 1 < 2;\n//</script>"));
        assert!(out.contains("<p>Text 1 &lt; 2 &amp; 3 &gt; 0 end</p>"));
        assert!(out.contains("<svg><style><![CDATA[rect { fill: blue; }]]></style></svg>"));
    }

    #[test]
    fn strips_xhtml_namespace_prefix_and_inserts_missing_head() {
        let input = r#"<xhtml:html xmlns:xhtml="http://www.w3.org/1999/xhtml">
<xhtml:body><xhtml:div class="x"/><xhtml:p>Hi</xhtml:p></xhtml:body>
</xhtml:html>"#;
        let out = normalize_xhtml_str_for_html5(input);
        assert!(out.starts_with("<!DOCTYPE html>\n"));
        assert!(out.contains("<html xmlns:xhtml=\"http://www.w3.org/1999/xhtml\">"));
        assert!(out.contains("<head></head><body><div class=\"x\"></div><p>Hi</p></body>"));
        assert!(out.contains("</html>"));
    }

    #[test]
    fn decodes_bom_and_legacy_charsets_and_rewrites_meta_charset() {
        // UTF-8 BOM
        let mut utf8_bom = vec![0xEF, 0xBB, 0xBF];
        utf8_bom.extend_from_slice(b"<html><head><title/></head><body><p>Hi</p></body></html>");
        assert!(normalize_xhtml_for_html5(&utf8_bom).contains("<title></title>"));

        // UTF-16LE BOM
        let sample =
            "<html><head><meta charset=\"utf-16\"/><title/></head><body><p>中文</p></body></html>";
        let mut utf16le = vec![0xFF, 0xFE];
        for u in sample.encode_utf16() {
            utf16le.extend_from_slice(&u.to_le_bytes());
        }
        let out_le = normalize_xhtml_for_html5(&utf16le);
        assert!(out_le.contains("<p>中文</p>"));
        assert!(out_le.contains("<meta charset=\"utf-8\"/>"));
        assert!(out_le.contains("<title></title>"));

        // UTF-16BE BOM
        let mut utf16be = vec![0xFE, 0xFF];
        for u in sample.encode_utf16() {
            utf16be.extend_from_slice(&u.to_be_bytes());
        }
        let out_be = normalize_xhtml_for_html5(&utf16be);
        assert!(out_be.contains("<p>中文</p>"));
        assert!(out_be.contains("<meta charset=\"utf-8\"/>"));

        // GBK with XML encoding declaration + meta http-equiv
        let gbk_html = "<?xml version=\"1.0\" encoding=\"gbk\"?><html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=gb2312\"/><title/></head><body><p>你好世界</p></body></html>";
        let (gbk_bytes, _, _) = encoding_rs::GBK.encode(gbk_html);
        let out_gbk = normalize_xhtml_for_html5(&gbk_bytes);
        assert!(out_gbk.contains("<p>你好世界</p>"));
        assert!(out_gbk.contains("charset=utf-8"));
        assert!(out_gbk.contains("<title></title>"));

        // Valid UTF-8 with stale gb2312 meta charset: still decoded as UTF-8, meta rewritten to utf-8
        let stale_utf8 =
            "<html><head><meta charset=\"gb2312\"/></head><body><p>测试文本</p></body></html>"
                .as_bytes();
        let out_stale = normalize_xhtml_for_html5(stale_utf8);
        assert!(out_stale.contains("<p>测试文本</p>"));
        assert!(out_stale.contains("<meta charset=\"utf-8\"/>"));
    }
}
