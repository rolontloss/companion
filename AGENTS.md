# Agents

- [docs/apps.md](docs/apps.md): watch apps on the phone. The Apps tab, where the RPC code lives, one BLE link with
  several sessions, iOS background limits, settings pages (HTML), and why there are no web modules.
- [docs/miniapp-rpc.md](docs/miniapp-rpc.md): the services watch apps can call and their byte layouts.
  Keep method changes in sync with Android and iOS and the shared `ios/WireKit/Tests/WireKitTests/rpc-vectors.json`.
  The watch client lives in `fmctools/apps` under `crates/companion-rpc`. Speech and document grants are independent.
  Provider selection, upload consent and credentials stay on the phone.
- [docs/firmware-ota.md](docs/firmware-ota.md): the firmware update over the stock OTA, its test vectors, and how it was run
  against the cmf-watch-sdk emulator from the Android emulator.
- [docs/rescue.md](docs/rescue.md): Rescue a stuck watch. What it needs (a key the app already holds), the command,
  how it waits for the watch and how fast it gets there.
- [docs/faces.md](docs/faces.md): the faces on the watch. The list it reports, how many fit on each model, what a refused
  upload means, and why the app keeps no list of its own.
- [docs/widgets.md](docs/widgets.md): the watch's widget cards: the stock command, how the Watch Pro 2 and Watch 3 Pro differ,
  the catalog and its pictures, the test vectors.
- [docs/pages.md](docs/pages.md): apps as pages next to the watch face on a Watch 3 Pro (stub 69): the order, which apps declare a page,
  the 8-card room.

