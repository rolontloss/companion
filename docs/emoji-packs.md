# Emoji packs

The Store segment of the Apps tab has an Emoji shelf: the packs published in fmc.tools `emoji_packs`
(`published = true`). A pack's page shows its description, emoji count, size, version, author, source and the full
licence text, with Install and Restore Stock Emoji.

- What a pack is and how the watch takes it: cmf-watch-sdk `docs/emoji.md`. The raw `emoji28.font` (not a .wp2app)
  goes over the stub's install commands (BEGIN/DATA/END, the same `upload` app installs use) into slot `0xFD`;
  `DELETE 0xFD` brings back the stock 52. Code: `ios/WireKit/Sources/WireKit/Emoji.swift`,
  `android/.../wire/Emoji.kt`; app layer `ios/App/Emoji.swift`, `android/.../EmojiPacks.kt`.
- Only on a Watch Pro 2 whose stub is at least the pack's `stub` (and 15): checked before anything is sent
  (`emojiRefusal`); a too-old stub points to the Firmware page.
- The font opens at boot: after an install or a restore the app offers Restart Now (`AT REBOOT` on the shell,
  `KSession.reboot`) or Later.
- 128 B a request, ~2.7 KB an emoji: a 1.4 MB pack is ~11,000 requests, minutes. Progress shows on the page, Cancel
  stops between requests (the stub drops the half-written file at the next BEGIN). The transfer runs outside the page
  (iOS: a task on `EmojiPacks`, kept alive in the background by `bluetooth-central` as app installs are; Android: the
  view model's scope, with a 30 min timeout instead of kRun's 4 min).
- The watch can't say which pack it has (INFO on `0xFD` isn't defined), so the page doesn't show "Installed";
  Restore is always offered.
- Tests: `emoji-vectors.json`, made by `tools/emoji-vectors.py` with the SDK's own `wp2apps emoji install/remove`
  against a scripted stub; `EmojiTests.swift` / `EmojiTest.kt` also decode a store record.
