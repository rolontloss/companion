# pages-vectors.json: watch apps as pages next to the face, made by the SDK's own wp2apps code. Both apps' tests read it
# (WireKit Pages.swift, Android wire Pages.kt):
#   - "order": a card list, the pages to put on it nearest the face first, and the list that comes out
#     (wp2apps.cards.with_pages; "full" when the watch would not take that many cards), plus the pages read back
#   - "declared": INFO [slot, 1] replies (stub 41) and the flags in them (wp2apps.install.declared), null = empty slot
#   - "stubList": stub 42 keeps the pages apart from the card list: PAGES set requests for these pages
#     (wp2apps.cards.encode_pages), and replies with the pages in them (decode_pages); "bad" replies are refused
#   $CMF_SDK/.venv/bin/python tools/pages-vectors.py > ios/WireKit/Tests/WireKitTests/pages-vectors.json
# CMF_SDK: a cmf-watch-sdk checkout with stub 42's page list (default ~/Developer/pet/cmf-watch-sdk).
import asyncio, json, os, sys

sys.path.insert(0, os.path.join(os.path.expanduser(os.environ.get("CMF_SDK", "~/Developer/pet/cmf-watch-sdk")), "src"))
from wp2apps import install, package  # noqa: E402
from wp2apps.cards import (WP2, WP3, Cards, Mapped, View, Widgets, decode_pages, encode_pages, encode_set,  # noqa: E402
                            pages, with_pages)

stock3 = (Mapped(0x21), Mapped(0x19), Mapped(0x1A), Mapped(0x1B), Mapped(0x1C), Widgets(((0x0C, 0), (0x0B, 0))))
cases = [
    ("watch_3_pro", WP3, Cards(False, stock3), [4, 1]),
    ("watch_3_pro", WP3, Cards(False, stock3[:4] + (View(0x151 + 9),)), [9, 2, 0]),
    ("watch_3_pro", WP3, Cards(True, (Widgets(((WP3.app_widget, 3),)), View(0x151 + 3), View(0x151 + 5))), [5]),
    ("watch_3_pro", WP3, Cards(False, (View(0x151), View(0x151 + 1))), []),
    ("watch_3_pro", WP3, Cards(False, stock3), [0, 1, 2]),
    ("watch_pro_2", WP2, Cards(False, (View(0xB2), Widgets(((0x19, 0),)))), [3, 0]),
]
order = []
for device, wire, before, slots in cases:
    try:
        after = with_pages(before, slots, wire)
    except ValueError:
        order.append({"device": device, "before": encode_set(before, wire).hex(), "pages": slots, "full": True})
        continue
    assert pages(after, wire) == slots
    order.append({"device": device, "before": encode_set(before, wire).hex(), "pages": slots,
                  "after": encode_set(after, wire).hex()})


class Reply:
    def __init__(self, raw):
        self.raw = raw

    async def request(self, c1, c2, payload, expect, timeout=6.0):
        return self.raw


header = bytes.fromhex("57503241") + bytes(package.HEADER_SIZE - 4)
names = {1: "widget", 2: "page", 4: "face", 8: "widgetFull"}
declared = []
for raw in (b"\0" + header + b"WP2F\x03\x02\0\0", b"\0" + header + b"WP2F\x0e\0\0\0", b"\0" + header + bytes(8),
            b"\0" + header + b"XXXX\x02\0\0\0", b"\0"):
    got = asyncio.run(install.declared(Reply(raw), 0))
    flags = None if got is None else sum(bit for bit, n in names.items() if n.replace("widgetFull", "widget-full") in got)
    declared.append({"hex": raw.hex(), "flags": flags})
stub_list = {
    "set": [{"pages": p, "hex": encode_pages(p).hex()} for p in ([], [4, 1], [0, 1, 2, 3, 4, 5], list(range(24)))],
    "replies": [{"hex": (b"\0" + r).hex(), "pages": decode_pages(r)}
                for r in (b"\0", b"\x02\x07\x03", bytes([6, 1, 2, 3, 4, 5, 6]), bytes([24, *range(24)]))],
    "bad": [b"\0\x03\x01".hex(), b"\0".hex()],
}
for bad in stub_list["bad"]:
    try:
        decode_pages(bytes.fromhex(bad)[1:])
    except ValueError:
        continue
    raise AssertionError(bad)
print(json.dumps({"order": order, "declared": declared, "stubList": stub_list}, indent=1))
