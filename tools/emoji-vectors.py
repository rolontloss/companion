# emoji-vectors.json: an emoji pack's install and removal (cmf-watch-sdk docs/emoji.md), the requests the SDK's own
# wp2apps emoji install / remove send to a scripted stub. Both apps' tests read it (WireKit installEmoji, Android
# wire installEmoji).
#   ~/Developer/pet/cmf-watch-sdk/.venv/bin/python tools/emoji-vectors.py > ios/WireKit/Tests/WireKitTests/emoji-vectors.json
# CMF_SDK: the cmf-watch-sdk checkout with docs/emoji.md (default ~/Developer/pet/cmf-watch-sdk).
import asyncio, json, os, struct, sys

sys.path.insert(0, os.path.join(os.path.expanduser(os.environ.get("CMF_SDK", "~/Developer/pet/cmf-watch-sdk")), "src"))
from wp2apps import emoji, install as inst  # noqa: E402


class Stub:
    """Answers INFO 0xFE with `stub`, BEGIN/END/DELETE with OK and DATA with the offset reached; records the rest."""
    def __init__(self, stub: bytes):
        self.stub, self.calls = stub, []

    async def request(self, c1, c2, payload, expect):
        if c2 == inst.INFO:
            return self.stub
        self.calls.append([c2, payload.hex()])
        if c2 in inst.DATA_OPCODES.values():
            return b"\0" + struct.pack("<I", struct.unpack_from("<I", payload)[0] + len(payload) - 4)
        return b"\0"


def stub_reply(version, model=None):
    return (b"\0" + struct.pack("<IB", version, 4) + (bytes([model]) if model else b"")).hex()


pack = emoji.build({0x1F600: bytes(emoji.GLYPH)})
ok = Stub(bytes.fromhex(stub_reply(15)))
glyphs = asyncio.run(emoji.install(ok, pack))
removed = Stub(bytes.fromhex(stub_reply(15)))
asyncio.run(emoji.remove(removed))
refused = []
for reply, why in ((stub_reply(14), "stub 14: before the emoji slot"), (stub_reply(15, inst.MODEL_WP3), "a Watch 3 Pro")):
    s = Stub(bytes.fromhex(reply))
    try:
        asyncio.run(emoji.install(s, pack))
        raise SystemExit(f"install took: {why}")
    except ValueError:
        assert not s.calls
    refused.append({"stub_reply_hex": reply, "note": why})
print(json.dumps({
    "slot": emoji.EMOJI_SLOT, "stub": emoji.STUB_EMOJI, "pack_hex": pack.hex(), "glyphs": glyphs,
    "stub_reply_hex": stub_reply(15),
    "install": ok.calls, "remove": removed.calls, "refused": refused,
}, indent=1))
