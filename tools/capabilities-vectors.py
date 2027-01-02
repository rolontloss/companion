# capabilities-vectors.json: what the watch says it can do (stub 73, CAPS) and its app list in pages (LIST), read by
# the SDK's own wp2apps code. Both apps' tests read it (WireKit Capabilities.swift, Android wire):
#   - "caps": CAPS replies and what wp2apps.install.caps reads from them (features as the bit mask of caps.rs)
#   - "pages": LIST replies and the slot -> package CRC they carry (wp2apps.install.app_crcs, one page each)
#   - "derived": app slots of stubs older than 73, by wp2apps.install.slots
#   $CMF_SDK/.venv/bin/python tools/capabilities-vectors.py > ios/WireKit/Tests/WireKitTests/capabilities-vectors.json
# CMF_SDK: a cmf-watch-sdk checkout with stub 73 (default ~/Developer/pet/cmf-watch-sdk).
import asyncio, json, os, struct, sys

sys.path.insert(0, os.path.join(os.path.expanduser(os.environ.get("CMF_SDK", "~/Developer/pet/cmf-watch-sdk")), "src"))
from wp2apps import install  # noqa: E402


class Replies:
    """A session that answers each request with the next of `replies`."""
    def __init__(self, *replies):
        self.replies = list(replies)

    async def request(self, c1, c2, payload, expect, timeout=6.0):
        return self.replies.pop(0)


def caps_reply(model, slots, pages, order, features, stub, build):
    return bytes([0, install.CAPS_LAYOUT, model, slots, pages, order]) + struct.pack("<II", features, stub) + build + bytes(4)


def page_reply(slots, nxt, crcs):
    return bytes([0, slots, nxt, len(crcs)]) + b"".join(struct.pack("<BI", s, c) for s, c in crcs)


caps = []
for args in ((install.MODEL_WP3, 128, 24, 128, 0x2FF, 73, bytes.fromhex("f207fa317ef83800")),
             (install.MODEL_WP2, 24, 0, 24, 0x587, 73, bytes.fromhex("0123456789abcdef")),
             (install.MODEL_WP3, 128, 24, 128, 0x2FB, 74, bytes(8))):
    raw = caps_reply(*args)
    got = asyncio.run(install.caps(Replies(raw)))
    bits = sum(1 << install.CAPS_FEATURES.index(f) for f in got.features)
    caps.append({"hex": raw.hex(), "appSlots": got.app_slots, "pageSlots": got.page_slots,
                 "orderFields": got.order_fields, "features": bits, "build": got.build or None})

pages = []
for slots, nxt, crcs in ((128, 48, [(s, 0x1000 + s) for s in range(0, 48, 2)]),
                         (128, 128, [(127, 0xDEADBEEF)]),
                         (24, 24, [])):
    raw = page_reply(slots, nxt, crcs)
    # a last page, so app_crcs reads just this one
    got = asyncio.run(install.app_crcs(Replies(raw if nxt >= slots else raw, page_reply(slots, slots, []))))
    pages.append({"hex": raw.hex(), "slots": slots, "next": nxt, "crcs": {str(k): v for k, v in sorted(got.items())}})

derived = [{"stub": stub, "model": model, "appSlots": install.slots(install.Stub(stub, 3, model))}
           for model in (install.MODEL_WP2, install.MODEL_WP3) for stub in (1, 7, 8, 25, 26, 28, 29, 70, 71, 72)]

json.dump({"caps": caps, "pages": pages, "derived": derived}, sys.stdout, indent=1)
print()
