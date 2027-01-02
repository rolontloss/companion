# notification-icons-vectors.json: the notification icon pack ("WPIC", stub 31, slot 0xF9) and its fnv1a32, written
# straight from the wire spec here rather than through the app's code, so both ports are checked against a third one.
#   python3 tools/notification-icons-vectors.py ios/WireKit/Tests/WireKitTests/notification-icons-vectors.json
import json, struct, sys, zlib


def fnv1a32(data):
    value = 0x811C9DC5
    for byte in data:
        value = ((value ^ byte) * 0x01000193) & 0xFFFFFFFF
    return value


def trimmed(name, limit=31):
    out = b""
    for character in name:
        encoded = character.encode()
        if len(out) + len(encoded) > limit:
            break
        out += encoded
    return out


# id, name, one RGB565 value for all of its pixels; the Cyrillic name is cut at 31 bytes between two letters
icons = [("net.whatsapp.WhatsApp", "WhatsApp", 0xF800),
         ("org.whispersystems.signal", "Signal", 0x07E0),
         ("com.apple.MobileSMS", "Сообщения и звонки для всех друзей", 0x001F),
         ("com.burbn.instagram", "Instagram", 0xFFFF)]
ordered = sorted(icons, key=lambda icon: fnv1a32(icon[0].encode()))
header = b"WPIC" + struct.pack("<HHHH", 1, len(icons), 48, 1) + bytes(4)
first_pixels = 16 + 40 * len(icons)
index = b""
for position, (app_id, name, _) in enumerate(ordered):
    name_bytes = trimmed(name)
    index += struct.pack("<IIB", fnv1a32(app_id.encode()), first_pixels + position * 4608, len(name_bytes))
    index += name_bytes + bytes(31 - len(name_bytes))
pixels = b"".join(struct.pack("<H", pixel) * 2304 for _, _, pixel in ordered)
pack = header + index + pixels
hashes = [[text, fnv1a32(text.encode())] for text in ["", "a", "foobar", "net.whatsapp.WhatsApp", "com.apple.MobileSMS"]]
json.dump({"fnv1a32": hashes,
           "pack": {"icons": [{"id": app_id, "name": name, "pixel": pixel} for app_id, name, pixel in icons],
                    "head_hex": (header + index).hex(), "size": len(pack), "crc32": zlib.crc32(pack)}},
          open(sys.argv[1], "w"), indent=1, ensure_ascii=False)
