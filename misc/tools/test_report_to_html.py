#!/usr/bin/env python3
"""Self-check: report_to_html.py must not emit script-capable links or attributes.

Standard library only. Run from anywhere:

    python3 misc/tools/test_report_to_html.py

Exit 0 when every case passes, 1 otherwise. PCSR finding M-3: a markdown link
with a javascript: target, or with a quote in the URL, produced an executable
href or an injected attribute.
"""

import re
import sys
from html.parser import HTMLParser
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from report_to_html import convert  # noqa: E402

# Kept independent of the converter's own constants, so the check does not
# inherit a mistake in them.
SAFE_SCHEMES = {"http", "https", "mailto"}
_SCHEME_RE = re.compile(r"^([A-Za-z][A-Za-z0-9+.\-]*):")


class _Tags(HTMLParser):
    """Collects every start tag with its attributes, as a browser would decode them."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.tags: list[tuple[str, list[tuple[str, str | None]]]] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        self.tags.append((tag, attrs))


def _tags(md: str) -> list[tuple[str, list[tuple[str, str | None]]]]:
    p = _Tags()
    p.feed(convert(md))
    p.close()
    return p.tags


def _hrefs(md: str) -> list[str]:
    return [v or "" for t, attrs in _tags(md) if t == "a" for k, v in attrs if k == "href"]


def _event_attrs(md: str) -> list[str]:
    return [k for _, attrs in _tags(md) for k, _ in attrs if k.startswith("on")]


def _unsafe_hrefs(md: str) -> list[str]:
    bad = []
    for h in _hrefs(md):
        m = _SCHEME_RE.match(h.strip())
        if m and m.group(1).lower() not in SAFE_SCHEMES:
            bad.append(h)
    return bad


# (name, markdown, check) -- check returns an error string, or "" when it passes.
CASES = [
    ("javascript: scheme is not linked",
     "[x](javascript:alert(1))",
     lambda md: f"unsafe href {_unsafe_hrefs(md)}" if _unsafe_hrefs(md) or _hrefs(md) else ""),
    ("mixed-case JavaScript: is not linked",
     "[x](JaVaScRiPt:alert(1))",
     lambda md: f"unsafe href {_unsafe_hrefs(md)}" if _unsafe_hrefs(md) or _hrefs(md) else ""),
    ("data: scheme is not linked",
     "[x](data:text/html,<script>alert(1)</script>)",
     lambda md: f"unsafe href {_hrefs(md)}" if _hrefs(md) else ""),
    ("quote with spaces cannot inject an attribute",
     '[x](https://a" onmouseover="b)',
     lambda md: f"event attribute {_event_attrs(md)}" if _event_attrs(md) else ""),
    ("quote without spaces cannot inject an attribute",
     '[x](https://a"onmouseover="b)',
     lambda md: (f"event attribute {_event_attrs(md)}" if _event_attrs(md)
                 else "" if _hrefs(md) == ['https://a"onmouseover="b']
                 else f"href not preserved as one escaped value: {_hrefs(md)}")),
    ("single quote cannot break out either",
     "[x](https://a'onmouseover='b)",
     lambda md: f"event attribute {_event_attrs(md)}" if _event_attrs(md) else ""),
    ("encoded colon does not smuggle a scheme",
     "[x](javascript&#58;alert(1))",
     lambda md: f"unsafe href {_unsafe_hrefs(md)}" if _unsafe_hrefs(md) else ""),
    ("https link is kept",
     "[doc](https://docs.aws.amazon.com/redshift/)",
     lambda md: "" if _hrefs(md) == ["https://docs.aws.amazon.com/redshift/"] else f"got {_hrefs(md)}"),
    ("mailto link is kept",
     "[mail](mailto:someone@example.com)",
     lambda md: "" if _hrefs(md) == ["mailto:someone@example.com"] else f"got {_hrefs(md)}"),
    ("relative path is kept",
     "[detail](detail/skew.csv)",
     lambda md: "" if _hrefs(md) == ["detail/skew.csv"] else f"got {_hrefs(md)}"),
    ("fragment is kept",
     "[top](#summary)",
     lambda md: "" if _hrefs(md) == ["#summary"] else f"got {_hrefs(md)}"),
    ("ampersand in a query string round-trips",
     "[q](https://example.com/?a=1&b=2)",
     lambda md: "" if _hrefs(md) == ["https://example.com/?a=1&b=2"] else f"got {_hrefs(md)}"),
    ("rating word inside a URL is not rewritten",
     "[x](https://example.com/RED)",
     lambda md: "" if _hrefs(md) == ["https://example.com/RED"] else f"got {_hrefs(md)}"),
]


def main() -> int:
    failed = 0
    for name, md, check in CASES:
        err = check(md)
        if err:
            failed += 1
            print(f"  FAIL  {name}: {err}")
        else:
            print(f"  ok    {name}")
    print()
    if failed:
        print(f"FAIL: {failed} of {len(CASES)} case(s) failed.")
        return 1
    print(f"PASS: {len(CASES)} case(s).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
