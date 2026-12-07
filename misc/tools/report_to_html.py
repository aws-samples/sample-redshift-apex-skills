#!/usr/bin/env python3
"""Convert a Redshift APEX markdown report to a self-contained HTML file.

Produces a single HTML file with embedded CSS and no external dependencies —
uses only the Python standard library, so the output is safe to email or attach.

Usage:
    python3 report_to_html.py <report>.md [-o <output>.html]

Skills MUST call this script rather than hand-writing HTML. Hand-written HTML
drifts in structure between reports and loses the rating colors that make a
report skimmable.
"""

import argparse
import html
import re
import sys
from pathlib import Path

CSS = """
:root {
  --fg: #16191f; --muted: #5f6b7a; --bg: #ffffff; --line: #d5dbdb;
  --green: #037f0c; --amber: #8d6605; --red: #d13212; --unknown: #5f6b7a;
  --accent: #0972d3; --code-bg: #f4f4f4;
}
* { box-sizing: border-box; }
body {
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "Helvetica Neue",
    "Hiragino Sans", "Noto Sans JP", Arial, sans-serif;
  color: var(--fg); background: var(--bg); line-height: 1.6;
  max-width: 62rem; margin: 0 auto; padding: 2.5rem 1.5rem 5rem;
}
h1 { font-size: 1.9rem; margin: 0 0 1.5rem; padding-bottom: .6rem;
     border-bottom: 3px solid var(--accent); }
h2 { font-size: 1.35rem; margin: 2.5rem 0 .8rem; padding-bottom: .3rem;
     border-bottom: 1px solid var(--line); }
h3 { font-size: 1.1rem; margin: 1.8rem 0 .6rem; }
h4 { font-size: 1rem; margin: 1.4rem 0 .5rem; color: var(--muted); }
table { border-collapse: collapse; width: 100%; margin: 1rem 0; font-size: .92rem; }
th, td { border: 1px solid var(--line); padding: .5rem .7rem; text-align: left;
         vertical-align: top; }
th { background: #f2f3f3; font-weight: 600; }
tr:nth-child(even) td { background: #fafafa; }
code { background: var(--code-bg); padding: .12rem .35rem; border-radius: 3px;
       font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
       font-size: .88em; }
pre { background: var(--code-bg); border: 1px solid var(--line); border-radius: 4px;
      padding: .9rem 1rem; overflow-x: auto; }
pre code { background: none; padding: 0; font-size: .85rem; line-height: 1.5; }
blockquote { margin: 1rem 0; padding: .6rem 1rem; border-left: 4px solid var(--accent);
             background: #f2f8fd; color: var(--muted); }
ul, ol { padding-left: 1.6rem; }
li { margin: .25rem 0; }
hr { border: 0; border-top: 1px solid var(--line); margin: 2rem 0; }
a { color: var(--accent); }
.rating { font-weight: 700; }
.rating-green   { color: var(--green); }
.rating-amber   { color: var(--amber); }
.rating-red     { color: var(--red); }
.rating-unknown { color: var(--unknown); }
.draft-banner {
  background: #fff8e5; border: 1px solid #d9b300; border-left: 5px solid #d9b300;
  border-radius: 4px; padding: .8rem 1rem; margin: 0 0 1.8rem; font-weight: 600;
}
.footer { margin-top: 4rem; padding-top: 1rem; border-top: 1px solid var(--line);
          color: var(--muted); font-size: .82rem; }
"""

# Ratings and severities that get colored. Word-boundary matched, applied only
# outside code spans so a literal "RED" inside SQL is left alone.
RATING_CLASSES = {
    "GREEN": "green", "AMBER": "amber", "RED": "red", "UNKNOWN": "unknown",
    "READY": "green", "GOOD": "green", "FAIR": "amber", "RISKY": "amber",
    "NOT READY": "red", "OPTIMIZED": "green", "NEEDS WORK": "amber",
    "CRITICAL": "red", "HIGH": "red", "MEDIUM": "amber", "LOW": "unknown",
}
# Longest first so "NOT READY" wins over "READY".
_RATING_RE = re.compile(
    r"\b(" + "|".join(re.escape(k) for k in
                      sorted(RATING_CLASSES, key=len, reverse=True)) + r")\b"
)


# Link schemes allowed in href. Anything else (javascript:, data:, vbscript:, ...)
# renders the link text as plain text. Scheme-less targets (relative paths,
# #fragments) are allowed.
SAFE_SCHEMES = {"http", "https", "mailto"}
_SCHEME_RE = re.compile(r"^([A-Za-z][A-Za-z0-9+.\-]*):")
_CONTROL_RE = re.compile(r"[\x00-\x20\x7f]")


def _safe_href(escaped_url: str) -> str | None:
    """Return an attribute-safe href, or None if the target must not be linked.

    The input has already been through html.escape(quote=False), so it is
    unescaped first to see the URL the browser would see, then re-escaped with
    quote=True so a quote in the URL cannot close the attribute.
    """
    url = html.unescape(escaped_url)
    # Browsers drop whitespace and control characters inside a scheme
    # ("java\tscript:"), so any of them makes the scheme check unreliable.
    if _CONTROL_RE.search(url):
        return None
    m = _SCHEME_RE.match(url)
    if m and m.group(1).lower() not in SAFE_SCHEMES:
        return None
    return html.escape(url, quote=True)


def _rate(text: str) -> str:
    return _RATING_RE.sub(
        lambda m: f'<span class="rating rating-{RATING_CLASSES[m.group(1)]}">'
                  f"{m.group(1)}</span>",
        text,
    )


def _inline(text: str) -> str:
    """Escape, then apply inline markdown. Code spans are protected first."""
    spans: list[str] = []
    links: list[str] = []

    # \x00 and \x01 delimit the placeholders below; input must not forge them.
    text = text.replace("\x00", "").replace("\x01", "")

    def stash(m: re.Match) -> str:
        spans.append(m.group(1))
        return f"\x00{len(spans) - 1}\x00"

    def link(m: re.Match) -> str:
        # Built here and stashed, so the rating pass below never rewrites
        # text inside an href attribute.
        label = _rate(m.group(1))
        href = _safe_href(m.group(2))
        links.append(label if href is None else f'<a href="{href}">{label}</a>')
        return f"\x01{len(links) - 1}\x01"

    text = re.sub(r"`([^`]+)`", stash, text)
    text = html.escape(text, quote=False)
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
    text = re.sub(r"(?<![\w*])\*([^*\n]+)\*(?![\w*])", r"<em>\1</em>", text)
    text = re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", link, text)
    text = _rate(text)
    text = re.sub(r"\x01(\d+)\x01", lambda m: links[int(m.group(1))], text)

    def unstash(m: re.Match) -> str:
        return f"<code>{html.escape(spans[int(m.group(1))], quote=False)}</code>"

    return re.sub(r"\x00(\d+)\x00", unstash, text)


def _is_separator(row: str) -> bool:
    cells = [c.strip() for c in row.strip().strip("|").split("|")]
    return bool(cells) and all(re.fullmatch(r":?-{2,}:?", c) for c in cells)


def _table(rows: list[str]) -> str:
    def cells(r: str) -> list[str]:
        return [c.strip() for c in r.strip().strip("|").split("|")]

    out = ["<table>"]
    header, body = None, rows
    if len(rows) >= 2 and _is_separator(rows[1]):
        header, body = rows[0], rows[2:]
    if header:
        out.append("<thead><tr>")
        out += [f"<th>{_inline(c)}</th>" for c in cells(header)]
        out.append("</tr></thead>")
    out.append("<tbody>")
    for r in body:
        if _is_separator(r):
            continue
        out.append("<tr>")
        out += [f"<td>{_inline(c)}</td>" for c in cells(r)]
        out.append("</tr>")
    out.append("</tbody></table>")
    return "".join(out)


def convert(md: str) -> str:
    lines = md.split("\n")
    body: list[str] = []
    i = 0
    list_stack: list[str] = []

    def close_lists() -> None:
        while list_stack:
            body.append(f"</{list_stack.pop()}>")

    while i < len(lines):
        line = lines[i]
        stripped = line.strip()

        # fenced code
        if stripped.startswith("```"):
            close_lists()
            i += 1
            buf: list[str] = []
            while i < len(lines) and not lines[i].strip().startswith("```"):
                buf.append(lines[i])
                i += 1
            i += 1
            body.append(
                "<pre><code>"
                + html.escape("\n".join(buf), quote=False)
                + "</code></pre>"
            )
            continue

        if not stripped:
            close_lists()
            i += 1
            continue

        # table
        if stripped.startswith("|"):
            close_lists()
            rows = []
            while i < len(lines) and lines[i].strip().startswith("|"):
                rows.append(lines[i])
                i += 1
            body.append(_table(rows))
            continue

        # heading
        m = re.match(r"(#{1,6})\s+(.*)", stripped)
        if m:
            close_lists()
            lvl = len(m.group(1))
            body.append(f"<h{lvl}>{_inline(m.group(2))}</h{lvl}>")
            i += 1
            continue

        if re.fullmatch(r"(-{3,}|\*{3,}|_{3,})", stripped):
            close_lists()
            body.append("<hr>")
            i += 1
            continue

        if stripped.startswith(">"):
            close_lists()
            buf = []
            while i < len(lines) and lines[i].strip().startswith(">"):
                buf.append(lines[i].strip().lstrip(">").strip())
                i += 1
            text = " ".join(buf)
            cls = ' class="draft-banner"' if "DRAFT" in text.upper() else ""
            tag = "div" if cls else "blockquote"
            body.append(f"<{tag}{cls}>{_inline(text)}</{tag}>")
            continue

        # lists
        m = re.match(r"[-*+]\s+(.*)", stripped)
        if m:
            if not list_stack or list_stack[-1] != "ul":
                close_lists()
                list_stack.append("ul")
                body.append("<ul>")
            body.append(f"<li>{_inline(m.group(1))}</li>")
            i += 1
            continue

        m = re.match(r"\d+[.)]\s+(.*)", stripped)
        if m:
            if not list_stack or list_stack[-1] != "ol":
                close_lists()
                list_stack.append("ol")
                body.append("<ol>")
            body.append(f"<li>{_inline(m.group(1))}</li>")
            i += 1
            continue

        # paragraph
        close_lists()
        buf = []
        while i < len(lines) and lines[i].strip() and not re.match(
            r"^\s*(#{1,6}\s|[-*+]\s|\d+[.)]\s|\||>|```)", lines[i]
        ):
            buf.append(lines[i].strip())
            i += 1
        if buf:
            body.append(f"<p>{_inline(' '.join(buf))}</p>")
        else:
            i += 1

    close_lists()

    title = "Redshift APEX Report"
    for line in lines:
        if line.strip().startswith("# "):
            title = line.strip()[2:].strip()
            break

    return (
        "<!DOCTYPE html>\n"
        '<html lang="en"><head><meta charset="utf-8">\n'
        '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
        f"<title>{html.escape(title, quote=False)}</title>\n"
        f"<style>{CSS}</style>\n</head><body>\n"
        + "\n".join(body)
        + '\n<div class="footer">Generated by a Redshift APEX skill. '
          "This report is a draft for human review — validate every finding "
          "against your environment before acting on it.</div>\n"
          "</body></html>\n"
    )


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Convert a Redshift APEX markdown report to self-contained HTML."
    )
    ap.add_argument("input", help="path to the markdown report")
    ap.add_argument("-o", "--output", help="output path (default: input with .html)")
    args = ap.parse_args()

    src = Path(args.input)
    if not src.is_file():
        print(f"error: not a file: {src}", file=sys.stderr)
        return 1
    if src.stat().st_size > 20 * 1024 * 1024:
        print("error: input exceeds 20 MB; refusing to convert", file=sys.stderr)
        return 1

    dst = Path(args.output) if args.output else src.with_suffix(".html")
    dst.write_text(convert(src.read_text(encoding="utf-8")), encoding="utf-8")
    print(f"wrote {dst}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
