# Pages

The Pages screen on the Watch tab picks which watch apps get a page of their own next to the watch face, and in what
order a swipe from the face shows them. It works on a Watch 3 Pro with stub 69 or later (cmf-watch-sdk
`docs/abi-1.4.md`, "Several pages and declarations over INFO"). On another watch or an older stub the row is off and
says why.

| | iOS | Android |
|---|---|---|
| Wire format, order rules | `WireKit/Pages.swift` | `wire/Pages.kt` |
| Screen | `App/Watch/Pages.swift` | `Pages.kt` |
| Vectors | `pages-vectors.json` (`tools/pages-vectors.py`, the SDK's `wp2apps.cards` and `wp2apps.install`) | the same file |

## What it reads and writes

- **The order, stub 70 and later.** The stub keeps the pages apart from the card list: `PAGES` (`0x90AB`) over K reads
  them (`[0]`) or sets them (`[1, n, slots]`), nearest the face first, and answers the pages as the watch has them
  now. Pages an older stub left in the card list come back in that answer too. The card list and its 8 cards are not
  touched, and no stock session is opened.
- **The order, stub 69.** A page is a card `View(0x151 + slot)` in the card list that Widgets edits
  (`docs/widgets.md`, command `0x906D` over the stock session), so Nothing X has to be closed. The screens form a ring
  with the face in it (`docs/widgets.md`): a swipe left from the face opens the list's first card, a swipe right its
  last one. On a Watch 3 Pro the watch's own "Add page" puts pages at the end of the list, so `CardFormat.withPages`
  puts them last, the page nearest the face at the very end, and keeps every other card where it was. The Widgets
  page, which draws the whole list right of the face, shows these pages at the right end of its strip, nearest the
  face last. Save rereads the list first and stops if the watch changed it meanwhile, as Widgets does.
- **Which apps can have a page.** `INFO` with `[slot, 1]` over K answers the app's header and its `"WP2F"` record;
  the `PAGE` flag (2) means the app declares a page. The screen reads it for every installed app, over K on the same
  link before the stock session opens (`WatchSession` on iOS, `kLock` on Android).
- **Room on stub 69.** The list holds 8 cards in all, shared with the widget screens and the stock screens. A Watch 3 Pro ships
  with 6 (5 stock screens and a widget screen), so 2 pages fit next to them. The screen stops adding at 8 and says so.

The watch's own "Add page" and "Remove page" (a long press on an app's row) write the same list, so the screen shows
what they did after a read.
