# Widgets

The Widgets page on the Watch tab edits the cards a swipe from the watch face opens, on a Watch Pro 2 and a
Watch 3 Pro. It is the page Nothing X has, plus the tiles of the watch's own apps. One horizontal strip shows the
face and the screens right of it as the watch draws them: tap a free slot to add a tile, drag a tile to another
slot or screen (a full one swaps), hold a tile or a screen to delete it. Edits stay on the phone until "Save to the
watch", one write.

The watch lays tiles out in list order and never leaves a gap, so a tile always goes to the first free slot. A wide tile
after a lone small one runs off the screen there (seen in the emulator), so the app puts the wide one first
(`CardFormat.arrange`). Drops go through `CardFormat.move`, tested on both platforms.

| | iOS | Android |
|---|---|---|
| Wire format, layout rules | `WireKit/Cards.swift` | `wire/Cards.kt` |
| Page, picker | `App/Watch/WidgetsView.swift` | `Widgets.kt` |
| Catalog and tile pictures | `ios/App/Widgets/` | the same folder, as assets |

## The command

`0x906D`, answered by `0xA06D`, sealed with the **stock session key**, not K. So Nothing X has to be closed, like for a
watch face install, and the watch may ask to pair.

| Payload | Meaning |
|---|---|
| `00` | read; the answer is `01 wrap count cards…` |
| `01 wrap count cards…` | replace the whole list; the answer is `00` |

`wrap` is the watch's `cycle_scrolling_sw`. In the emulator it changes nothing on either watch, so the page hands it back as
read and has no switch for it. A card is one of:

| Bytes | Card |
|---|---|
| `01 n`, n × (`id`, `param`) | up to 4 tiles |
| `02`, `view` u16 LE | a full page by its view id |
| `03`, `key` u16 LE | a stock page by its key, Watch 3 Pro only |

| | Watch Pro 2 | Watch 3 Pro |
|---|---|---|
| `param` | u8 | u16 LE |
| Cards shown | 7 (the watch stores 8) | 8 |
| Tile of a watch app | id `0x40`, param slot + 1 | id `0x18`, param slot + 1 |
| Page of a watch app | view `0xF8` + slot | view `0x151` + slot |
| Apps' tiles from stub | 5 | 32 |

The screens form a ring with the face in it on both watches (emulator, 1.0.0.73 and 1.0.1.77): a finger moving left opens the
list's first card, a finger moving right its last one, only because the ring closes there. The watch has no screens of its
own on the left, so the page shows the face and then the whole list to the right of it, in the list's order.

A set replaces everything, so the app never writes a list it didn't read:

- Save reads the list again first. If it changed on the watch since the page was opened, nothing is written and the page
  shows the new one.
- After the write it reads once more: the watch may drop what it doesn't know.
- A tile or page missing from the catalog stays in its card and goes back as it came.

An app's own page (`02` + its view) is shown and can be moved or deleted, but not added: the watch doesn't tell the phone
which apps declare one. `wp2apps cards set view:0xF8` adds it.

figOS replaces the stock launcher and has no such cards, so the row is hidden there. Cinder can't be told from FMC over
BLE; its stub leaves out the widgets it removed when it draws the card.

## Catalog and pictures

`widgets.json` has one entry per watch (`device` of the store): `wide` and `circle` ids (the rest are small squares), the
families the picker shows, with `params` where a widget comes in kinds (a workout's type), and the stock `pages`.
Pictures are `<device>-<id>[_<param>].webp` and `<device>-page<key>.webp`, cut from frames of the emulator with no data
on it. A widget without a picture shows its name.

## Checks

`card-vectors.json` comes from cmf-watch-sdk's own encoder via `tools/card-vectors.py` (its header has the command); both
ports read it. The pages open without a watch in a debug build:

```bash
xcrun simctl launch 'iPhone 17e' tools.fmc.companion -widgets watch_3_pro
adb shell am start -n tools.fmc.companion/.MainActivity --es widgets watch_pro_2
```

The command was tried against the emulator only, not on a real watch yet.
