# Watch apps on the phone

The Apps tab on iOS and Android lists the apps on the watch, plus the ones that asked for something but are gone from
the watch now. Each app's page has a switch for every service it asked for. An app whose store package has a higher
header version than the one on the watch goes under "Updates", with a link to its page on fmc.tools. The companion
reads the first 64 bytes of each store package for that: the listing's `version` text doesn't match the header for SDK
examples like Workout. The services themselves and their byte
layouts are in [miniapp-rpc.md](miniapp-rpc.md). This file covers how the phone side works and why it looks the way it
does.

## Where the code is

Android, under `android/app/src/main/java/tools/fmc/companion/`:

| File | What it does |
|---|---|
| `wire/Rpc.kt` | The RPC itself: parses a watch app's request, encodes the reply and the error codes. Pure Kotlin except `answer`, which checks the grant and runs the service |
| `RpcService.kt` | Foreground service that keeps the link and answers requests one at a time, in order |
| `Services.kt` | The services: calendar, location, weather, notifications, http |
| `wire/Audio.kt` | Validates speech requests and assembles recording blocks |
| `SpeechService.kt`, `SpeechProvider.kt` | Runs transcription and applies the provider order for each app |
| `DeviceSpeech.kt`, `WhisperSpeech.kt` | On-device recognition and optional Whisper-compatible uploads |
| `Documents.kt` | Lists and updates files in the folder chosen for each app |
| `Grants.kt` | What the user allowed per app, and the "app wants X" notification |
| `Apps.kt` | The Apps tab, an app's page, store names and icons |
| `wire/WeatherCard.kt` | Weather's widget card from the weather records, and when a session sends it |
| `wire/Session.kt`, `wire/Frame.kt` | Session, encryption and frames under the RPC |
| `BleLink.kt` | GATT client on the link Nothing X already holds. Not tested on a real watch yet (FMC-9) |

iOS has the same split: `ios/WireKit` for the wire format, `ios/App/Services/RPCListener.swift`, `PhoneServices.swift`,
`Permissions.swift` and `Apps.swift`.

Speech and documents have independent grants. The user can enable speech while keeping uploads off,
or allow a notes app to use a folder without enabling speech. In Speech settings, turning on cloud
transcription reveals provider order, endpoint, model and API key. Saving with uploads off keeps the
provider configuration on the phone. Remove the provider to erase the saved configuration.

A watch app sends audio and requests results by operation ID. It never selects a provider or supplies
credentials. A new recording or cancellation invalidates earlier work. Document requests use opaque
file IDs and revisions, so clients can detect a changed file before overwriting it.

To build your own companion, take the transport (`Session`, `Frame`, `BleLink`) as it is. Then write your own `Rpc`
and services, and check them against `ios/WireKit/Tests/WireKitTests/rpc-vectors.json`. New methods go into
miniapp-rpc.md first.

## The Installed list

The top is the watch, as on the Firmware page: its first seven apps in the menu's order on the screen, how many apps
and free slots, one tick a slot. Before the watch is read it has Connect right there; on stock firmware, Open Firmware.
Asks nobody answered yet go above the list under "Waiting for your answer", with Allow and Don't Allow (Allow asks for
the phone's permission too, as the switch on the app's page does). With two updates or more, Update All installs them
one after another, as replies carry no request id, and stops at the first failure. Get or Update before the watch is
read connects first. A failure says what failed and why; Try Again where trying again can help (a store app, not a
file). Rows don't show the slot: the app's page has it, under Information, with Delete last.

DEBUG: iOS `-apps <state>`, Android `adb shell am start -n tools.fmc.companion/.MainActivity --es demo <state>` open the tab
with a made-up watch and the real store; states in `AppsDemo` (none, stock, empty, installed, updates, asks, full, store).

## The Store

The Store segment (`ios/App/Apps/Store.swift`, `android/.../Store.kt`) is one list of every app for this watch, most
downloaded first, narrowed in place. On top are the category chips with how many apps each has, the biggest first; All
clears every filter. The menu next to the list's title sorts (newest, recently updated, popular, name) and narrows by Show
(all, not installed, installed, with an update) and Companion (standalone, FMC Companion, its own companion app). Until
something is picked or searched for, updates for the watch's apps and a shelf of new ones sit above the list. Newest goes
by the record's `created`, as the shelf on fmc.tools does.

The search field is always in sight. Every word has to be in the app's name, summary, author or category; apps with the
search in their name come first, and the chips then count the matches. A listing is found by package slug, then by name:
figOS and the App Loader both have a Calendar, so a figOS app never takes a name another app has (`StoreApps`).

The store's records carry no category, so the site works it out (fmc_frontend `store/lib/app-catalog.ts`,
`resolveCatalog`): a "Category: …" or "Companion: …" line in the description, else its table of the shelf's apps, else
a guess from the words. `AppCatalog` in WireKit and the Android wire is that, table included, checked against
`app-catalog-vectors.json` (tools/app-catalog-vectors.ts: the published records as they were, plus made-up ones). An app
the site adds to its table later falls to the guess here until the table is copied again and the vectors made again.

## Install from a file

The + on the Installed list (shown once the watch is read) takes a `.wp2app` from Files / the document picker, for
app developers whose computer can't hold the link to the watch. It goes through the same `install` as a store package:
the app's own slot, else the first free one; a loader package goes to slot `0xFF` as it is, without the app order
patched in. A file without the `WP2A` header is refused before anything is sent.

## Apps for one watch

An app package can name the watches it runs on (cmf-watch-sdk `docs/abi-1.4.md`, "Watch models": the models byte of
its `WP2F` record; none = every watch). The store's `device` on an app record is read from it: `""` every watch,
`watch_pro_2` or `watch_3_pro` that one only. The All list leaves out an app for another watch unless it is on this
watch, and `install` (store or file) checks the byte against the connected watch first (`packageDevices`, WireKit
and `wire/Install.kt`), as `wp2apps install` and the loader do.

## Order and slots

Edit on the Installed list (iOS EditButton and drag, Android Edit and up/down arrows) sets the order of the apps
on the watch. It is a list of package names kept on the phone per watch (iOS UserDefaults `app-order`, keyed by the
watch's BLE identifier; Android prefs `app`, `order|<watch id>`), and the list shows that order; apps it doesn't name
come after, by slot.

The order reaches the watch inside the loader package (cmf-watch-sdk `docs/app-order.md`): Done patches the store's
loader with the names in its `WP2ORDER` table (`setOrder` in WireKit and the Android wire, checked against
`order-vectors.json` from the SDK's own `package.set_order`, made by `tools/order-vectors.py`), re-signs it and
installs it to slot `0xFF`, about 54 KB. `Busy` (the Apps menu or an app on screen) leaves it unsent; it goes on the
next read of the watch. Update App Loader installs the patched loader too, and the Firmware page compares the watch's
loader CRC with that, so an ordered loader doesn't read as outdated. A store loader without the table (older than the
feature) can't carry the order: it stays on the phone.

The table takes 16 names, or 24 in a loader for 24 app slots (`orderCapacity`); names past that stay on the phone.

The stub has 8 app slots before version 8, 16 from it, and 24 from version 29 on a Watch Pro 2 and 26 on a Watch 3 Pro
(`appSlots` in WireKit and the Android wire). The version and the model are INFO on slot `0xFE`; `readLoader`,
`installed` and `install` read that many.

## Widget icons in packages

An app may carry the icons of its widget card in a `WP2W` trailer after the relocation table (cmf-watch-sdk
`docs/app-icons.md`, "Widget icons"). `body_crc` and the header don't count it, so the 64-byte header the Apps tab
reads says the same with and without icons. `install` (WireKit, the Android wire) reads the stub first:

- stub 10 or later gets the file as it is. The stub checks the trailer's own CRC; with a damaged one the app installs
  without icons, so the phone doesn't check it too.
- an older stub refuses any byte past the header's sizes, so it gets the file cut there: byte for byte the package
  packed without icons, damaged trailer or not.

A trailer adds up to 77 KB (16 icons of 4800 B); Weather's ten add 48 KB.

## Weather's card

The companion keeps the widget card of the store's Weather app (package `weather`) fresh: now and the next three hours,
as a `columns` record pushed to stub 10 or later. The record, the icon order and the gate are in
[miniapp-rpc.md](miniapp-rpc.md), "Weather's card". On each platform:

- It runs in the services' loop and only there: iOS `RPCListener` (in the foreground and in the wakes it gets anyway),
  Android `RpcService` (so only with the services switched on). On connect, then when the hour changes: iOS sees that
  within 5 s while it runs, Android within a minute.
- It uses the forecast cached for the `weather` service. An expired one is fetched for the phone's last known location:
  the card never asks for a fix and never prompts. A forecast fetched for an old location that way isn't reused for
  the app's own `weather` request, which takes a fix as before.
- It stays out of installs, face and firmware sessions and the wait for a flashed watch to restart.
- The slot and the stub come from one read per session. Reading again before each push would drop an install another
  host has open (INFO does that; PUSH doesn't). So an app another host put into Weather's slot meanwhile would get
  the card until the next reconnect; the companion's own installs restart the session.

## What the phone keeps for watch apps

- Grants, pending asks and "Show text on the watch": `Permissions` (UserDefaults) / `Grants` (prefs "grants").
- Headers per (package, host): Keychain / SecureStore. Cookies: in memory. Both go with Reset permissions.
- `storage` (0x60–0x62): one file per key, iOS `Application Support/storage` excluded from backup, Android
  `noBackupFilesDir/storage`; `KeyValueStore` in WireKit and the wire. Delete from the Watch clears it, Reset
  permissions doesn't (it is the app's data, not an answer of the user's).
- Settings: the keys an app reads with `storage.get` and never writes with `storage.put` are values the user gives it
  (a server's address, a card). The app's page lists them under Settings as text fields, saved into the same store;
  iOS keeps which keys were read and written in `<package as hex>.keys` next to the package's folder, outside its
  quota. A value that looks like a token (`Bearer …`, or a JSON Web Token) is refused there and in an `fmc://set` link
  (`looksSecret`), since a setting goes to the watch: a token goes in Headers, where "Add Bearer Token" writes
  `Authorization: Bearer …` and the value stays masked. iOS only so far.
- Background jobs (0x90): `Jobs` (UserDefaults "rpc-jobs" / prefs "jobs"), run by `RPCListener` / `RpcService` while
  the link is up, delivered with the stub's `PUSH` (stub 8+, cmf-watch-sdk `docs/widget-push.md`) into the app's
  widget card or start blob. Reset permissions and Delete from the Watch clear them.

What one platform can't do answers `UNAVAILABLE` there and stays out of `caps`: notifications, media on iOS,
reminders on Android. Details per method in [miniapp-rpc.md](miniapp-rpc.md).

## Settings pages

An app can bring its own settings screen: `apps/<slug>/settings.html` in fmctools/apps (`figos/<slug>/` for figOS), one HTML file with its CSS and
JS inside. With one there, the app's page in the companion has a Settings row that opens it in a web view, instead of
the plain fields iOS lists, and its row on the Installed list has a gear that opens it directly. It runs only while
it's on the screen. Code: `SettingsPage.swift` in WireKit and `ios/App`, `wire/SettingsPage.kt` and `SettingsPage.kt` on Android.

For an app you're working on, pick **Preview Settings** under + in Apps and choose
the sideload file. No watch or store listing needed. Try the controls and close the page: its values go away with it.
Install the same file and the gear is there before the app first reads a key. With the watch disconnected,
open + and pick the app by name to edit its saved settings. Preview always starts with empty values.

The phone keeps the page per watch. A failed install leaves it alone. Removing the app clears it, and installing
a plain file brings back the usual store lookup. On the next read the phone drops pages for apps missing from
the watch or with a different version or image CRC. It can’t tell if another installer put the same build back.

The sideload file is a native `.wp2app`, widget icons and all, then the HTML (1–262144 bytes of UTF-8), its byte
count as a little-endian u32 and `FMC1`. Only the companion reads that last part. It sends the original package
to the watch and keeps the page only if the install succeeds. Use the plain package for other installers.

A file can name any app. Only install files you trust: their pages can read and write that app's values.
They have just `get`, `set` and `haptic`, including in preview. Calls that use hosts, headers or sign-ins
fail with `denied`. If your page needs those calls, catch `denied` and explain which controls need the store
page. Leave the local controls usable so someone can still try them before signing in.

What a store page has, on both platforms, each call a Promise:

| Call | What it does |
|---|---|
| `fmc.get(key)` | The app's stored value as text, or null. The same store as the watch's `storage.get`; a key that starts with `_` is the page's alone, which the watch can't read and only uses as `$_key$` in a request ([miniapp-rpc.md](miniapp-rpc.md), "Phone-only values") |
| `fmc.set(key, value)` | Saves it; `""` deletes the key. 1–512 bytes of UTF-8, no control characters but `\n` (a list, one item a line) |
| `fmc.setHeader(host, name, value)` | A header for the app's requests to that host, a token say; `""` removes it. Kept in the Keychain / SecureStore, never sent to the watch |
| `fmc.headers(host)` | The names of the headers set for the host, `Authorization` for a sign-in too. No call reads a value back |
| `fmc.setSecret(host, name, value)` | A key for a service that takes it in the address, the path or the body; `""` removes it. Kept like a header, never sent to the watch: the watch app writes `$name$` where the key goes and the phone fills it in ([miniapp-rpc.md](miniapp-rpc.md), "Secrets"). `name` as a header's |
| `fmc.secrets(host)` | The names of the secrets saved for the host |
| `fmc.request(method, url, body)` | A web request from the phone, with the host's headers, sign-in and cookies: `{status, body}`, the body as text, at most 256 KiB. For a Test button or a list to pick from. `#keep=a,b.c` at the end of the address cuts a JSON reply to those fields first, as for the watch ("Phone-only values"), so a long list fits: up to 4 MiB is read before the cut |
| `fmc.phoneOnly` | `true` where phone-only values (`_` keys, `$_key$`, `#keep=`) work. A page that needs them says to update the companion when it is missing |
| `fmc.login(host, {authorize, token, client, scope})` | Signs the user in (below); from then on the app's requests to that host carry the access token |
| `fmc.logout(host)` | Forgets the sign-in on the phone. The service isn't told |
| `fmc.haptic(kind)` | A touch felt under the finger, unless the user has them off: `tap` (something is picked up), `tick` (a step passed, a switch flipped), `error` (refused). Newer than the rest: call it as `fmc.haptic?.("tick")` |

A refusal is an Error whose message is `invalid`, `token` (a token given to `set`, it belongs in `setHeader`), `full`,
`denied` (the user said no, or closed the sign-in) or `failed` (no answer, or the service refused the sign-in).
`request` and `login` ask the user to allow the host if they haven't answered yet, the same answer the watch's
requests need; one they denied before stays denied until they change it on the app's page. Setting a header puts the host on the app's page as waiting for an answer, so the user can allow it before the
watch asks, and Reset permissions finds the header. A `host` is a name (`a–z 0–9 - . _`, any case) or an IPv6
address with or without its brackets, as `new URL(…).hostname` gives it; no port.

```html
<input id="url" placeholder="https://ha.example.net"> <input id="token" type="password">
<button id="save">Save</button>
<script>
  fmc.get("ha.url").then(v => url.value = v ?? "")
  save.onclick = async () => {
    await fmc.set("ha.url", url.value)
    if (token.value) await fmc.setHeader(new URL(url.value).hostname, "Authorization", "Bearer " + token.value)
  }
</script>
```

A key that goes in the address, with a fallback for a companion from before `setSecret` (the watch app then adds
the stored `key` itself, so it crosses the link):

```html
<input id="key" type="password"> <button id="save">Save</button>
<script>
  save.onclick = async () => {
    if (fmc.setSecret) {
      await fmc.setSecret("api.example.com", "key", key.value)
      await fmc.set("key", "")
    } else await fmc.set("key", key.value)
  }
</script>
```

The watch app asks for `https://api.example.com/v1/x?key=$key$`, or with the stored `key` when there is one.

### Signing in

`fmc.login` is OAuth 2 with PKCE (S256), as a public client: there's no client secret, a page is public. `authorize`
and `token` are the service's two addresses, both https, `client` the client id, `scope` optional. The app opens
`authorize` in the system's sign-in window (`ASWebAuthenticationSession`, a Custom Tab), takes the code back at
`fmc://auth` and trades it for tokens itself. Code: `OAuth.swift` in WireKit and `Login.swift` in `ios/App`,
`wire/OAuth.kt` and `Login.kt` on Android.

- The page and the watch never see a token. It's kept like a header, per app and host, and goes when the app is deleted
  from the watch or its permissions are reset. A sign-in replaces an `Authorization` header and the other way round.
- The access token is renewed on the way to a request: a minute before it ends, or on the next request after a 401.
  When the service has ended the sign-in (`invalid_grant`), it's dropped, and the watch gets the 401 without it.
- The service has to know `fmc://auth`. Home Assistant looks for it on the client id's own page: `client` is
  `https://fmc.tools/`, whose head has `<link rel="redirect_uri" href="fmc://auth">`. Elsewhere it's registered with
  the client id.
- Only for a service that lets other people's apps sign its users in. Claude's subscription, for one, doesn't.

### Telling the watch

After `set`, `setHeader`, `setSecret`, `login` or `logout` the phone sends `R1C` ([miniapp-rpc.md](miniapp-rpc.md), "Settings
changed") to the watch app if it's the one on the screen, half a second after the last call, so one Save is one message.

- The page itself gets no network (a content security policy ahead of its first byte, images from `data:` only), can't
  navigate or open links, and has no `localStorage`. It reaches its own app's values, and through `request` the hosts the user allowed.
- It's read from the main branch on GitHub when the Installed list or the app's page opens, so a merge there
  publishes it and the PR review is the gate. Offline, it's there if it was read since the companion started.
- Its look is its own; it starts from the system font and `color-scheme: light dark`.
- An installed figOS app's page has the same settings, headers and permissions as any other's; its settings page is
  `figos/<slug>/settings.html`.

## A watch with figOS

figOS draws the whole screen and shows no stock or fmc.tools faces. Its own faces are figOS apps that draw the face
(figOS `face_draw`), in the store as apps with `device` "figos" and the author's `Category: Watch faces` line. On a watch
that runs it the Watch faces tab shows those instead of the catalog (`WatchApp.figosFaces`), and the Store on the Apps
tab leaves them out; Installed lists them with the other apps. The user picks a face on the watch, by holding it, or on
the Watch tab.

The Watch tab shows the faces that are on the watch as it does the stock's: figOS's own and the installed apps'
(`LoaderState.figosFaces`, read with the app list by the console's `faces`). A tap sends `face <id>`; Delete is `app
remove`, for installed apps only. The app faces' pictures are the store's; figOS's own are bundled shots of its
simulator (`figos-md`, `-bd`, `-cd`; `drawable-nodpi/figos_*`), and a face without one shows its first letter. A figOS
from before 2026-12-22 doesn't know `faces`: no list, and the watch at the top says "figOS".

The app leaves out the stock's faces and Widgets. The services answer figOS's apps too ([miniapp-rpc.md](miniapp-rpc.md),
"Who is asking"). The phone tells figOS the time ("The time"), and figOS's find-phone tile rings the phone ("Find my
phone"). Background refresh and Weather's card don't run: figOS takes no PUSH. A pending ask shows only on the firmware
its app is for. A link to a catalog face says why it isn't opened. Firmware and Rescue stay: they are the way back.

`runsFigos` (`Watch`, `AppModel`) is the last successful read, saved: the app opens on the catalog before it reads
the watch, and a dropped link must not bring the catalog back. Screenshots: `-apps figos` (iOS), `--es demo figos` (Android).

## One link, several sessions

There's one BLE link, the one Nothing X holds, but more than one client can use it. Android shares the LE link between
apps' GATT clients, so we connect next to Nothing X without a bind or a popup. We already run two sessions on it
ourselves: `RPCListener` and the watch check in `Watch.refresh`.

The catch is that replies don't carry a request id. Every session sees every reply, so requests have to go one at a
time. `WatchSession` on iOS and `kLock` (`Watch.kt`) on Android do that between our own sessions. Another host sending its
own requests at the same moment can still take our reply, and nothing guards against that.

The watch is read again by itself in two cases. When the listener's link comes back after a drop (a restart, out of
range), `Watch.linkCameBack` / `AppModel.linkCameBack` runs `check()`: not before the user's first read, not
within 30 s of the last one, not while a restart is awaited (`recheckDue` in WireKit and the wire). Installs, flashes
and K jobs stop the listener, so they never meet that read. After a firmware is sent, `awaitRestart` /
`afterFlash` reads the watch every 20 s for up to 10 min (`retry`) until it answers with the new stub; the Watch tab
and Firmware page say "The watch is installing the update…" meanwhile. App installs and deletes, the order and
App Loader updates call `check()` themselves.

Installing a watch face is the exception. The stock session binds the watch, so `RPCListener` stops for the install
and the user has to close Nothing X first.

## iOS in the background

With `bluetooth-central`, iOS wakes the app on each BLE notify from the watch and gives it about 10 seconds. That's why
every method answers within 8 s. `beginBackgroundTask` keeps the reply going until it's sent, but there's no extra time
to count on.

- Swiped away by the user: the app doesn't run at all until it's opened again.
- Killed by the system: CoreBluetooth state restoration could bring it back. We don't use it yet, so the listener is
  gone until the next launch.
- After a reboot and before the first unlock, keychain items with the default protection can't be read, so there's no K.
- Nobody knows yet whether a notify on the link Nothing X holds wakes our app at all. The DEBUG Wake probe
  (`ios/App/Settings/WakeProbe.swift`) checks it, and it hasn't been run on hardware. If it doesn't wake, services on iOS only
  work while the app is open.

## Why not web modules

The idea came up to do it like KernelSU: each module is config plus a web UI, and the app is a JS bridge to a web
renderer. It doesn't fit here.

The phone side runs in the background almost all the time. A web UI needs its screen open, so when a watch app asks for
the weather with the phone in a pocket, nothing is there to answer. That's the hard part, and a web layer just sits
next to it.

Then there's the App Store. Downloading third-party JS that changes what the app does runs into guideline 2.5.2.
KernelSU never goes through review. We do.

Permissions are the third problem. Each watch app gets its own grant for calendar, location or notifications, and
native code checks the OS permission before any service runs. A JS bridge would have to expose all of that again and
keep modules from getting around it. A fixed list of methods is much easier to get right.

A settings page (above) is the one exception, and none of this applies to it in the same way: it's only needed while
it's on the screen, it adds no service, and its calls reach only its own app's values and the hosts the user allowed. App Review hasn't seen one
yet.

So the phone side stays a small set of native services. A new capability is a new method in miniapp-rpc.md, not code
loaded at runtime. Anyone who needs something much bigger can build their own companion on the same wire protocol.

## Ringtone

Watch, Ringtone (iOS, Watch 3 Pro only) sets the watch's call ring to a part of a video or a sound file. WireKit
`Ringtone` reads the file's sound at 16 kHz mono, cuts 1 to 10 s, makes it as loud as it goes, and encodes AAC-LC in
ADTS frames at about 24 kbit/s, the form of the watch's own sounds. It then stores it as the watch does (`.act`: two
mark bytes, each byte pair swapped and XORed) and writes it into the store's Ringtone app (fmctools/apps,
`apps/ringtone`) behind its `RINGTONE` mark: length, CRC, sound, then the package's image and header CRCs again.
Listen plays the converted AAC, so the owner hears the lower quality first. Put It on the Watch installs that package
as any store app goes, so the 16 or 24 slots and Busy work as they do for the Store.

Opened on the watch, the app copies the ten other sounds from `/NAND:K/` to `/NAND:/tone_*`, saves the ringtone as
`tone_ring1.act`, reads every copy back, and only then points the sound manager at that folder. That is one word
in RAM (firmware 1.0.1.77), so a restart brings the watch's own ring back. The app sends `r1`, on (1) or not (0), and
the sound's CRC: `RPCListener` hands it to `RingtoneModel`, which counts it as on only for the sound this phone sent
last. While it is on, every connect writes `Ringtone.switchCommands(own: true)` to the watch's debug shell, provided
the watch is a Watch 3 Pro with the patched firmware and the app is still on it. Use the Watch's Own Ring writes
`switchCommands(own: false)`. The shell gives no reply to these over Bluetooth, so the phone can't read them back.

Until the store has the Ringtone app, a build can carry its package: put `ringtone.wp2app` (an apps build against the
stub-24 SDK) in `ios/Bundled/`, which git ignores, and the "Bundled watch apps" build phase copies it into the app. The
store's package wins once there is one. Android doesn't have Ringtone yet.
