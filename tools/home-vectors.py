#!/usr/bin/env python3
"""The `home` section of ios/WireKit/Tests/WireKitTests/rpc-vectors.json (docs/miniapp-rpc.md, "0xA0-0xA4 Home"),
written from the doc's byte layouts on their own, so the Swift encoder and the watch's decoder are checked against
something neither of them made. Run: python3 tools/home-vectors.py (rewrites the section in place)."""
import json, struct
from pathlib import Path

VECTORS = Path(__file__).resolve().parent.parent / "ios/WireKit/Tests/WireKitTests/rpc-vectors.json"
KINDS = ["light", "switch", "outlet", "fan", "thermostat", "lock", "garage", "door", "window", "blind",
         "temperature", "humidity", "contact", "motion", "leak", "smoke"]
SECURE = {"lock", "garage", "door", "window"}


def cut(s, n):
    out = b""
    for ch in s:
        u = ch.encode()
        if len(out) + len(u) > n:
            break
        out += u
    return out


def head(live, fahrenheit, hidden, count):
    return bytes([(1 if live else 0) | (2 if fahrenheit else 0) | (4 if hidden else 0), min(count, 255)])


def room(r):
    d = struct.pack("<HBB", r["id"], min(r["count"], 255), min(r["on"], 255))
    return d + (cut(r["name"], 24) if r["show"] else b"")


def clamp16(v):
    return max(-32768, min(32767, v))


def control(c):
    lv = c["level"] is not None
    flags = (1 if c["on"] else 0) | (0 if c["reachable"] else 2) | (4 if c["kind"] in SECURE else 0) | (8 if lv else 0) \
        | (0 if c["known"] else 16) | (32 if c["switchable"] else 0) | (64 if c["attention"] else 0)
    d = struct.pack("<HBBhhhhBB", c["id"], KINDS.index(c["kind"]) + 1, flags, clamp16(c["level"] or 0), clamp16(c["now"]),
                    clamp16(c["min"] if lv else 0), clamp16(c["max"] if lv else 0), min(c["step"] if lv else 0, 255),
                    min(c["state"], 255))
    return d + (cut(c["name"], 32) if c["show"] else b"")


def scene(s):
    return struct.pack("<HB", s["id"], 4 if s["secure"] else 0) + (cut(s["name"], 32) if s["show"] else b"")


def ctl(**kw):
    c = dict(id=1, kind="light", name="", on=False, reachable=True, known=True, switchable=False, attention=False,
             level=None, now=0, min=0, max=0, step=0, state=0, show=True)
    c.update(kw)
    return c


heads = [dict(live=True, fahrenheit=False, hidden=False, count=3), dict(live=False, fahrenheit=True, hidden=True, count=0),
         dict(live=True, fahrenheit=True, hidden=True, count=31)]
rooms = [dict(id=1, count=4, on=2, name="Living Room", show=True),
         dict(id=300, count=1, on=0, name="Living Room", show=False),
         dict(id=7, count=12, on=0, name="A very long room name that will be cut", show=True),
         dict(id=9, count=2, on=1, name="Кухня у окна и стола", show=True)]
controls = [
    ctl(id=12, kind="light", name="Floor Lamp", on=True, switchable=True, level=80, min=0, max=100, step=1),
    ctl(id=12, kind="light", name="Floor Lamp", on=True, switchable=True, level=80, min=0, max=100, step=1, show=False),
    ctl(id=13, kind="switch", name="Kettle", switchable=True, reachable=False, known=False),
    ctl(id=14, kind="thermostat", name="Hall", level=215, now=-35, min=100, max=380, step=5, state=1),
    ctl(id=15, kind="lock", name="Front Door", on=True, switchable=True, state=1),
    ctl(id=16, kind="garage", name="Garage", switchable=True, attention=True, state=4),
    ctl(id=17, kind="blind", name="Bedroom blind", on=True, switchable=True, level=40, now=35, min=0, max=100, step=1, state=2),
    ctl(id=18, kind="temperature", name="Porch", now=1234),
    ctl(id=19, kind="motion", name="Stairs motion sensor with a long name", on=True),
]
scenes = [dict(id=40, secure=True, name="Good Night", show=True), dict(id=41, secure=False, name="Movie", show=False),
          dict(id=65534, secure=False, name="Wake up and turn everything on in the house", show=True)]


def set_args(hexs):
    out = []
    for h in hexs:
        b = bytes.fromhex(h)
        ok = len(b) == 6 and b[2] <= 1 and b[5] <= 1
        v = struct.unpack("<h", b[3:5])[0] if len(b) >= 5 else 0
        if ok and b[2] == 0 and v not in (0, 1):
            ok = False
        e = {"hex": h, "ok": ok}
        if ok:
            e.update(id=struct.unpack("<H", b[:2])[0], what=b[2], value=v, confirm=b[5] == 1)
        out.append(e)
    return out


def scene_args(hexs):
    out = []
    for h in hexs:
        b = bytes.fromhex(h)
        ok = len(b) == 3 and b[2] <= 1
        e = {"hex": h, "ok": ok}
        if ok:
            e.update(id=struct.unpack("<H", b[:2])[0], confirm=b[2] == 1)
        out.append(e)
    return out


section = {
    "head": [dict(**h, hex=head(**h).hex()) for h in heads],
    "rooms": [dict(**{"in": r}, hex=room(r).hex()) for r in rooms],
    "controls": [dict(**{"in": c}, hex=control(c).hex()) for c in controls],
    "scenes": [dict(**{"in": s}, hex=scene(s).hex()) for s in scenes],
    # id 12 on; id 12 level 50; id 15 secured with confirm; what 2; power 2; short; confirm 2; level -5
    "set_args": set_args(["0c0000010000", "0c0001320000", "0f0000010001", "0c0002010000", "0c0000020000", "0c00000100",
                          "0c0000010002", "0c0001fbff00"]),
    "scene_args": scene_args(["280001", "290000", "2800", "280002", "28000100"]),
}

d = json.loads(VECTORS.read_text())
d["home"] = section
VECTORS.write_text(json.dumps(d, indent=1, ensure_ascii=False) + "\n")
print("home vectors:", {k: len(v) for k, v in section.items()})
