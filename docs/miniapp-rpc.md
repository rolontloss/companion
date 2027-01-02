# Miniapp services: RPC (draft)

A miniapp on the watch asks the phone for data the watch cannot reach: the phone's calendar, location, weather,
notifications, a web request. The phone answers from a fixed set of services written natively in both apps. No code
from the site runs on the phone, except an app's settings page while it's open ([apps.md](apps.md), "Settings
pages"). The first time an app calls a service, the phone asks the user; the answer is kept
per app.

Status: draft, being implemented. Byte layouts are fixed by `ios/WireKit/Tests/WireKitTests/rpc-vectors.json`, which
both apps test against (as `vectors.json`). A change to a vector is a change for both apps and the watch apps.

## Constraints this design follows

From cmf-watch-sdk (`docs/app-guide.md` §4, `docs/abi-1.4.md`):

- App messages are 1–128 bytes each way; the watch app has an inbox and an outbox of 4 messages each.
- Host → app goes to the running app only (`MSG`, slot `0xFF`); `NO_APP` otherwise. So the watch pulls: a closed
  miniapp gets nothing pushed.
- App → host arrives as `EVENT`, plain `seq ‖ slot ‖ data` (loader of 2026-11-13+). `slot` tells the phone which app
  asked.
- `text` draws at most 64 bytes; glyphs cover ASCII and Cyrillic only.
- The app has local wall-clock time (`time()`), so times go over the wire as local day + minute, no epoch or zones.
- **Anyone in BLE range can read K and with it every app message.** The SDK says not to send personal data. See
  "Personal data".
- iOS: the companion runs in the background only while woken by BLE (`bluetooth-central`), about 10 s per wake.
  Transcription runs asynchronously. Poll `result` with the operation ID returned by `start`. Whether a notify on the link Nothing X holds wakes the app at all is checked by the
  DEBUG Wake probe (`ios/App/Settings/WakeProbe.swift`) and not yet verified on hardware.

## Who is asking

The phone keeps the `slot` of each `EVENT` and maps it to the package name in that slot's `WP2A` header (`INFO`,
as `readLoader` reads it; cached, read again for a slot it has not seen or after an install). Grants are keyed by the
package name.

figOS's apps have no slots: every `EVENT` comes from figOS's own (`0xFC`). figOS says who asks in a message of its own
right before each request it forwards (`callers` vectors):

```
"R1" ‖ 'I' ‖ the app's id (1–15 of a-z 0-9 _ -)
```

It names the next `R1Q` only; an `R1Q` from `0xFC` without one is dropped. figOS forwards nothing but `R1Q` from an app
(`phone_send`), and only from the app on the screen, so one app can't name another. Any other `R1x` is dropped as before,
a companion from before figOS's apps could ask among them. On figOS there is no PUSH: `job.set` is kept and never runs.

ponytail: a package that takes another's name gets its grants. Fine while the owner installs every package; a
signature in the package header when the store installs apps for others.

## Permissions

Capabilities:

| Cap | Methods | OS permission |
|---|---|---|
| (none) | `caps`, `storage.*`, `phone.battery`, `job.*` (a job needs the cap of its request) | — |
| `calendar` | `calendar.events` | EventKit full access (iOS 17+ `requestFullAccessToEvents`); `READ_CALENDAR` |
| `reminders` | `reminders`, `reminders.complete`, `reminders.lists` | iOS: EventKit full access to reminders (`requestFullAccessToReminders`). Android: none, the methods answer `UNAVAILABLE` |
| `location` | `location` | When In Use, reduced accuracy is enough; `ACCESS_COARSE_LOCATION` |
| `weather` | `weather` | the same as `location` (the phone needs it; the watch gets no position) |
| `http:<host>` | `http.get` and `http.request` to that host | — |
| `notifications` | `notifications` | Android: notification listener access. iOS: none possible, the method answers `UNAVAILABLE` |
| `media` | `media.now_playing`, `media.control` | Android: notification listener access (the same switch as `notifications`). iOS: none possible, the methods answer `UNAVAILABLE` |
| `notify` | `notify` | iOS: notification authorization (a turned-off one drops it silently); Android: `POST_NOTIFICATIONS` |
| `transcription` | `audio.transcribe` | System speech recognition on the phone |
| `hosted` | Optional speech uploads | Phone-only endpoint, model and token per app |
| `home` | `home.rooms`, `home.controls`, `home.scenes`, `home.set`, `home.scene` | iOS: Home data access (HomeKit). Android: none, the methods answer `UNAVAILABLE` |
| `home.secure` | `home.set` on a lock, garage door, door or window, `home.scene` of a scene that touches one | the same as `home`; asked on its own, the first time such a write comes |

Flow:

1. A method whose cap this package has no answer for yet: reply `ASK`. The phone keeps a pending request
   (package, cap) and posts a local notification "‹package› wants ‹cap›" ("‹package› wants to read and change data
   on ‹host›" for `http.request`), at most once a day per pair.
2. The companion's Permissions screen (opened from that notification or from Settings) lists pending requests and
   every package's grants. Allow asks for the OS permission the cap needs, if it is not given yet; Deny is kept too.
3. Later calls: granted and OS permission on → the method runs; denied, or the OS permission is off → `DENIED`, and no
   new notification.
4. Each grant can be revoked on the same screen. Per package there is also one switch, "Show text on the watch"
   (off by default): calendar titles and notification text. See "Personal data".

A manifest on fmc.tools that declares caps ahead (a consent screen at install) can come later, when the site has a
collection for apps; it would only pre-fill these grants.

## Messages

All integers little-endian. Every RPC message opens with `R1`, so a miniapp keeps its own messages (any other prefix)
on the same channel. Only `R1Q` is a request, and only `R1C` and, with figOS, `R1T` and `R1F` (below) come without one;
any other `R1x` is dropped. An `R1Q` the phone cannot read (no method byte, unknown method, bad args) gets `BAD_REQUEST`
if it has an id byte, else it is dropped.

Request (watch → phone):

```
"R1" ‖ 'Q' ‖ id:u8 ‖ method:u8 ‖ args
```

Reply (phone → watch):

```
"R1" ‖ 'A' ‖ id:u8 ‖ status:u8 ‖ index:u8 ‖ total:u8 ‖ record
```

- `id` is the app's counter; the phone echoes it. The app ignores replies whose `id` is not its latest.
- A result of `total` records goes as `total` messages, `index` 0…total−1, one record each (≤ 121 bytes), sent with
  `KSession.send` (it retries `FULL`/`PAUSED`), so the app drains `recv` in its loop.
- Empty result or any error: one message, `index` 0, `total` 0, no record.
- The phone handles one request at a time, in order of arrival, and keeps no state per request, except the parts of
  a multi-part request (`http.request`, `storage.put`, `job.set`) not joined yet: one per package, whatever its method,
  and the open `audio.transcribe` stream with its last finished transcript: one per package.

### Settings changed

```
"R1" ‖ 'C'
```

Phone → watch, on its own (`changed` vector): the user changed the app's settings on its settings page
([apps.md](apps.md)), a stored value, a header or a sign-in. The app reads what it keeps from `storage.get` again and
repeats a request that was refused. On figOS the phone sends `"R1C" ‖ the app's id` (`changed_figos` vector), and figOS
hands the plain `R1C` to that app if it was the last to ask. It comes only to the app that's running and not paused, and may get lost: an app
still reads its settings when it starts and resumes.

### The time

```
"R1" ‖ 'T' ‖ time:u32 ‖ offset:i32
```

Phone → figOS only, on its own (`time_figos` vectors): UTC seconds since 1970 and the phone's offset from UTC in seconds
(east is positive). `RPCListener` / `RpcService` send it when the link comes up, every 6 h and when the phone's zone
changes (`FigosClock`). figOS sets its clock by it, and its zone when the offset is new; it doesn't answer, no app sees
it, and a figOS from before it drops it. It isn't the stock's time sync (`0x8004`): a watch more than 2 min ahead of the
phone answers that one with a factory recovery. The stock's link flag stays off too, so music still needs Nothing X.

### Find my phone

```
"R1" ‖ 'F' ‖ on:u8
```

figOS → phone (`find_figos` vectors): its find-phone tile was tapped, 1 ring, 0 stop. Only from slot `0xFC`; figOS sends
nothing of an app's but `R1Q`, so no app can. It needs no grant. The phone posts the "find my phone" alert of
[`0x51 notify`](#0x51-notify), as loud as each phone lets it, and answers a ring (not a stop) with the same message: 1 it
rings, 0 it can't (notifications are off). Without an answer in 8 s the tile goes off. figOS stops it after 60 s; Android
takes it away then by itself too. With Nothing X connected figOS rings through that instead.

### Multi-part requests

A request whose args don't fit one message comes as one or more `R1Q` with the same `id` and method, args
`index:u8 ‖ total:u8 ‖ chunk` (`chunk` ≤ 121 bytes, `total` 1–9, `index` 0…total−1 in order). The phone joins the
chunks per package and answers only after the last part; parts before it get no reply. `BAD_REQUEST`, and the
joined bytes so far are dropped, for: a part out of order (the first one not `index` 0, a gap, a repeat, a `total`
that changes), a part with a new `id` or another multi-part method before the last part of the open one (the new
part is refused; the app sends its request again from `index` 0), `total` 0 or over 9. Single-message methods in
between don't touch the open request. The joined payload is at most 9 × 121 = 1089 bytes.
- No answer at all (phone asleep, out of range, companion not running): the app shows its cached copy (`store`,
  4 KiB) and asks again after 3 s, then less often.

| `status` | |
|---|---|
| 0 `OK` | |
| 1 `BAD_REQUEST` | unknown method, bad args |
| 2 `DENIED` | the user denied the cap, or its OS permission is off |
| 3 `UNAVAILABLE` | the phone cannot answer now: no location fix, network down or timeout, iOS notifications |
| 4 `ASK` | the user has not answered yet; the phone asked. Show "Allow on your phone" |
| 5 `TOO_LARGE` | `http.get` / `http.request` body over 3751 bytes; `storage.put` over the package's quota |
| 8 `OPEN_PHONE` | the phone can do it only with the companion on its screen (`home.*` while iOS keeps it in the background); for a write it posted a notification that does it when tapped |
| 9 `UNKNOWN` | a write went out and no word came back in time: it may or may not have happened. Never sent again by itself |

A watch app built before a status reads any status it doesn't know as an error.

Text fields are UTF-8, cut by the phone to at most the stated size, at a character boundary (`utf8_cut` vectors:
64 Cyrillic-only bytes stay 64).
Characters the watch has no glyph for stay as they are (they draw as `?`).

## Methods

| Id | Method | Cap |
|---|---|---|
| `0x01` | `caps` | — |
| `0x10` | `calendar.events` | `calendar` |
| `0x11` | `reminders` | `reminders` |
| `0x12` | `reminders.complete` | `reminders` |
| `0x13` | `reminders.lists` | `reminders` |
| `0x20` | `location` | `location` |
| `0x30` | `weather` | `weather` |
| `0x40` | `http.get` | `http:<host>` |
| `0x41` | `http.request` | `http:<host>` |
| `0x42` | `audio.transcribe` | `transcription` |
| `0x50` | `notifications` | `notifications` |
| `0x51` | `notify` | `notify` |
| `0x60` | `storage.get` | — |
| `0x61` | `storage.put` | — |
| `0x62` | `storage.delete` | — |
| `0x70` | `phone.battery` | — |
| `0x80` | `media.now_playing` | `media` |
| `0x81` | `media.control` | `media` |
| `0x90` | `job.set` | the cap of its request |
| `0x91` | `job.delete` | — |
| `0xB0` | `home.rooms` | `home` |
| `0xB1` | `home.controls` | `home` |
| `0xB2` | `home.scenes` | `home` |
| `0xB3` | `home.set` | `home` (`home.secure` too for a lock, garage door, door or window) |
| `0xB4` | `home.scene` | `home` (`home.secure` too for a scene that touches one) |

### `0x01 caps`

Args: none. One record: the method ids this package may call now (granted and OS permission on), one byte each,
without `0x01` itself; `0x40` and `0x41` when any host is granted; the methods without a cap of their own (`0x60`–`0x62`, `0x70`, `0x90`, `0x91`) always,
after the others.
`0x42` is listed when `transcription` is granted. A miniapp calls it at start to tell "allow on your phone" from an empty result.

### `0x10 calendar.events`

Args: `from_day:i8 ‖ days:u8 ‖ limit:u8`. `from_day` 0 = today (phone's local date), `days` 1–7, `limit` 1–20;
out-of-range values are clamped. Events from the calendars visible in the system calendar app, sorted by start,
all-day events first within a day.

Record (`calendar`, `calendar_dates` vectors):

```
day:i8 ‖ start:u16 ‖ duration:u16 ‖ flags:u8 ‖ color:u16 ‖ title
```

| Field | |
|---|---|
| `day` | days from today, phone's local date |
| `start` | minute of the day, local; 0 for all-day |
| `duration` | real minutes from start to end (60 for 01:30–03:30 on a spring-forward day); all-day: 1440 × days |
| `flags` | bit 0 all-day, bit 1 tentative, bit 2 text hidden |
| `color` | calendar colour, RGB565 |
| `title` | ≤ 64 bytes; empty with bit 2 |

### `0x11 reminders`, `0x12 reminders.complete`, `0x13 reminders.lists`

iOS only. Android has no system reminders API another app can read (each app keeps its own), so all three answer
`UNAVAILABLE` there and `caps` never lists them.

`reminders`: args `limit:u8 [‖ list:u32]`, `limit` 1–20 (clamped). The incomplete reminders of every list, or with
`list` (a `reminders.lists` record's) of that list only, none if no list has it now; due ones first by day, in a
day the ones without a time first, then by minute; then the ones without a due date by list name, then title
(`reminders.order` vectors). Records (`reminders.records` vectors):

```
id:u32 ‖ day:i8 ‖ minute:u16 ‖ flags:u8 ‖ color:u16 ‖ title
```

| Field | |
|---|---|
| `id` | FNV-1a 32 of EventKit's `calendarItemIdentifier` (UTF-8): short, stable while the reminder lives (`reminders.ids`) |
| `day` | due date in days from today, negative when overdue; 0 without one |
| `minute` | due time, minute of the day, local; 0 without one |
| `flags` | bit 0 has a due date, bit 1 has a due time, bit 2 text hidden |
| `color` | the list's colour, RGB565 |
| `title` | ≤ 64 bytes; empty with bit 2 ("Show text on the watch", as calendar titles) |

`reminders.complete`: args `id:u32`. Marks that reminder complete; `OK`, no records. No incomplete reminder with
that id (done meanwhile, deleted): `BAD_REQUEST`.

`reminders.lists`: no args. Every reminders list, with no open reminders too, by name; at most 20. Records
(`reminders.lists` vectors):

```
list:u32 ‖ count:u8 ‖ flags:u8 ‖ color:u16 ‖ name
```

| Field | |
|---|---|
| `list` | FNV-1a 32 of EventKit's `calendarIdentifier` (UTF-8), what `reminders` takes |
| `count` | its incomplete reminders, at most 255 |
| `flags` | bit 2 text hidden |
| `color` | the list's colour, RGB565 |
| `name` | ≤ 64 bytes; empty with bit 2 (the same "Show text on the watch" switch) |

A companion older than this method answers it `BAD_REQUEST` and ignores the `list` of `reminders` (it sends every
list's): an app shows one list of all then.

### `0x20 location`

Args: none. One record (`location` vectors):

```
lat:i16 ‖ lon:i16 ‖ age:u16 ‖ place
```

`lat`, `lon` in 0.1° (about 10 km), rounded. `age` minutes since the fix, `0xFFFF` for older. `place` the locality
("Москва"), ≤ 32 bytes, may be empty. The phone uses its last known location and refreshes it while the companion
is in the foreground or when asked and allowed; no fix at all: `UNAVAILABLE`.

### `0x30 weather`

Args: `days:u8 [‖ hours:u8]`. `days` 0–7: daily records for days 0…days−1. `hours` 0–24, absent is 0: the hourly
record with that many hours from now. `hours` over 24 or a third byte: `BAD_REQUEST` (`weather_args` vectors).
Records, in this order (`weather` vectors):

```
current: 0:u8 ‖ temp:i16 ‖ code:u8 ‖ wind:u8 ‖ humidity:u8 ‖ age:u8
hourly:  2:u8 ‖ hour:u8 ‖ n × (temp:i8 ‖ code:u8 ‖ precip:u8)
daily:   1:u8 ‖ day:i8 ‖ min:i8 ‖ max:i8 ‖ code:u8 ‖ precip:u8
```

`temp` in 0.1 °C, `min`/`max` in °C, `wind` m/s, `humidity` and `precip` (probability) in %, `age` minutes since the
data was fetched (capped at 255), `day` 0 = today. `code` is a WMO weather code as Open-Meteo gives it (0 clear;
1–3 clouds; 45, 48 fog; 51–57 drizzle; 61–67 rain; 71–77 snow; 80–82 showers; 85, 86 snow showers; 95–99
thunderstorm). Source: WeatherKit on iOS (conditions mapped to these codes), Open-Meteo on Android. The phone caches
for 30 min and fetches with a 6 s timeout; nothing cached and no network: `UNAVAILABLE`.

The hourly record: one record for all hours, only when `hours` > 0 and the source has hours. `hour` is the local
hour (0–23) of the first entry: the hour that contains now, or a later one when the forecast only starts after it (then
no entry is now's). The entries are consecutive hours, `n` =
min(`hours`, what the source has), read from the record's length. An entry's `temp` is in °C; its `precip` has the
probability in bits 0–6 and bit 7 set when that hour is night. There are no sunrise or sunset times: they would
give the position away, and the watch gets none from `weather`.

On Android hours and days are on the phone's clock also when the forecast's place has another timezone: Open-Meteo is
asked in the phone's zone, so a day's range covers the phone's day, and the place's zone isn't sent to the watch.
On iOS WeatherKit's days start at midnight at the place; a day's `day` is the phone's date of its noon, which holds
while the place is within 12 hours of the phone's zone.

A companion from before `hours` (2026-11-20): Android answers `BAD_REQUEST` to two bytes of args, iOS reads `days`
and answers without the hourly record. An app asks again with `days` alone, or shows no hours.

### `0x40 http.get`

Args: the URL, UTF-8, `https://` only, ≤ 123 bytes. Cap `http:<host>` for the URL's host. GET with
`User-Agent: FMC-Companion`, the headers and cookies of (package, host) (see "Headers and cookies" under
`http.request`), 6 s timeout, redirects only within the same host. Records (`http` vectors):

```
first: code:u16 ‖ length:u16
then:  the body in chunks of 121 bytes
```

Any HTTP code is `OK` with that code; a body over 3751 bytes is `TOO_LARGE`; no answer in time or no network:
`UNAVAILABLE`. The app's own server should answer compactly: the watch has 4 KiB of storage.

### `0x41 http.request`

Any method, with a body, for an app that changes data on its server. A multi-part request (see "Multi-part
requests"); the joined payload (`http_request` vectors):

```
method:u8 ‖ url_len:u8 ‖ url ‖ body
```

`method` 0 GET, 1 POST, 2 PUT, 3 PATCH, 4 DELETE. `url` UTF-8, `https://` only. `body` is the rest, up to
9 × 121 − 2 − url_len bytes; GET takes none. Anything else (method 5+, `url_len` past the end, not https, GET with
a body) is `BAD_REQUEST`. Cap: the same `http:<host>` as `http.get`; the ask says the app wants to read and change
data on that host.

The reply is `http.get`'s: `code:u16 ‖ length:u16`, then the body in 121-byte chunks; a body over 3751 bytes is
`TOO_LARGE`; no answer in 6 s or no network: `UNAVAILABLE`. Redirects only within the same host; 301–303 turn into a
GET without the body, as browsers do.

#### Headers and cookies

Kept on the phone per (package, host) and put on `http.get` and `http.request` to that host. They never go to the
watch, and the phone never logs them.

- **Headers.** The user types name/value pairs (`Authorization: Bearer …`) on the app's page, under its
  `http:<host>` row, "Headers". iOS keeps them in the Keychain, Android in SecureStore (AES-GCM under a Keystore
  key). `User-Agent: FMC-Companion` unless the user sets their own. `Content-Type: application/json` when the body
  starts with `{` or `[` and the user set no `Content-Type`.
- **Secrets.** A key the service wants anywhere but a header: in the address (`?key=…`), in the path, or in the
  body. The app's settings page saves it once (`fmc.setSecret(host, name, value)`, [apps.md](apps.md)), and the
  watch app writes `$name$` where it goes: `https://api.example.com/v1/x?key=$key$`. The phone fills it in on the way
  out, percent-encoded in the address and as is in the body, so the key never crosses the link and costs the
  address only the placeholder's bytes. Only the secrets saved for the request's own host are filled in, and a
  request whose filled address names another host is refused (`BAD_REQUEST`). Kept with the headers, as a row named
  `$name`, which the user sees and can delete there; such a row is sent as no header. A name with no secret saved
  stays as written. An older companion sends `$name$` as is: the service then answers that the key is wrong.
- **Cookies.** A jar per (package, host): what the host sets comes back on the next request. In memory, so a login
  by cookie lasts while the companion runs. On iOS, cookies set on a redirect's own response are not kept.
- Reset permissions and Delete from the Watch clear both.

#### Phone-only values

For what must not cross the link at all: the address of a server in the user's home, the ids of the things there,
and what the server says about them beyond what the watch shows (`phone_only` vectors).

- **Kept by the page.** A storage key that starts with `_` belongs to the app's settings page, which saves it with
  `fmc.set` like any setting. The watch can't reach it: `storage.get`, `storage.put` and `storage.delete` on such a
  key are `BAD_REQUEST`.
- **Put in by the phone.** The watch app writes `$_key$` in `http.get` or `http.request`. A request may name them
  only when its address starts with one: that value is the whole start of the address, as the page saved it
  (`https://host:port`, a path if any), and the others are put in after it, percent-encoded in the address and as is
  in the body. `$_ha$/api/states/$_e3$` with `_ha` = `https://ha.example.net:8123` and `_e3` = `light.desk` goes
  out as `https://ha.example.net:8123/api/states/light.desk`. The cap, the ask, the headers and the cookies are the
  filled host's. A name with no value saved, a `$_key$` in a request whose address doesn't start with one, or an
  address that isn't https once filled is `BAD_REQUEST`. So a value only ever goes to the host the page saved.
- **Cut by the phone.** `#keep=` at the end of the address (the fragment, which no server sees) names the fields of
  a JSON reply the watch gets, at most 16, each 1–64 bytes of `A–Z a–z 0–9 _ - .`, a dot going into an object:
  `#keep=state,attributes.brightness`. An object comes back flat, with only the fields it has, in that order:
  `{"state":"on","attributes.brightness":128}`; `null` stays. An array comes back as an array of such objects (its
  other items dropped). `#keep=` with no fields: no body. A reply that isn't JSON: no body. With `#keep=` the phone
  reads up to 1 MiB before the cut; the 3751-byte limit applies to what is left. Any https address may carry it.
- **Never back.** Every value put in (3 bytes or more) is replaced by its `$_key$` in the reply before it goes to the
  watch, so a server that echoes the request can't send it there.
- A job (`job.set`) runs its request as written: no values, no cut.
- A companion from before this has no `_` keys for the watch to miss, but it sends `$_key$` as is and refuses the
  address as not https: `BAD_REQUEST`. A settings page knows by `fmc.phoneOnly` (true) and says to update instead of
  saving.

### `0x42 audio.transcribe`

**Watch apps (Rust)**

In the apps workspace, add `companion-rpc.workspace = true` under `[dependencies]`.
Request `transcription` for speech. Document access is separate and only needed if the app saves files.
Companion owns the cloud opt-in, provider order and credentials. Apps should never request `hosted` directly.

1. Send `audio_start(id)`. Handle non-OK statuses before passing the parsed reply to `SpeechSession::from_start(id, reply)`.
2. Send `session.chunk(seq, block)` for each encoded block in order, starting at zero. Cancel abandoned recordings with `session.cancel(id)`.
3. Send `session.finish(id)` with a new request ID. For `SPEECH_PENDING`, poll `session.result(id)` with fresh IDs. Starting again discards the pending result.
4. Handle `SPEECH_EMPTY` separately from errors. For `SPEECH_FINAL`, assemble the transcript records using `Transcript`.

See the compiled `SpeechSession` example in `crates/companion-rpc` and the recording lifecycle in `apps/dictate/src/model.rs`.

Speech to text on the phone: the app streams recorded audio, the phone transcribes it using the configured provider
order (**system speech recognizer first, optional hosted fallback** by default; configurable per app in Companion) and
answers the transcript.
- **System provider** (`SpeechRecognizer` on Android, `SFSpeechRecognizer` on iOS): requires on-device support and OS
  speech recognition permissions.
- **Hosted speech** requires explicit upload permission and a saved HTTPS endpoint, model and bearer token for that app. Companion keeps these together in encrypted storage and refuses redirects. Changing the URL requires a new token entry. The watch cannot configure a destination.
  The adapter accepts Whisper-compatible multipart APIs returning plain text.
  Configure one full HTTPS transcription URL per app without embedded credentials, query or fragment.
  A different authentication scheme, upload format or response schema needs a new Companion adapter.
  Keep provider selection, request encoding and response parsing on the phone. Watch apps use the same
  start, chunk, finish, result and cancel operations for every provider.
  Without a configured and permitted adapter the only provider is system speech.
- **Developer log (`rpc.log`)**: records only `<package> audio.transcribe [<system|hosted>] → <STATUS>` without audio,
  transcripts, or keys.

Grant `transcription` per app. The system provider runs locally. If the device or language lacks a local recognizer, the phone can only use hosted speech with a separate per-app upload grant and a configured key. No provider selection or key travels over the watch protocol.

A stream is one `start`, many `chunk`s and an async `finish`/`result` (or `cancel`), all using `audio.rs` framing:

| Step | Args | Answer |
|---|---|---|
| start | `00 01` | `OK`, one opaque 16-byte operation ID (`op`); the stream is open. A new start cancels previous work and drops an open stream and cached result |
| chunk | `01 seq:u16 block` | nothing; see below |
| finish | `02 op:16` | Record 0 is `SPEECH_PENDING` (`0`), `SPEECH_FINAL` (`1`) + transcript records, or `SPEECH_EMPTY` (`2`) |
| cancel | `03 op:16` | `OK`, no records; cancels active recognition or upload and drops the open stream and cached result |
| result | `04 op:16` | Poll for an in-flight `finish`: `SPEECH_PENDING`, `SPEECH_FINAL` + transcript records, or `SPEECH_EMPTY` |

Unknown steps are `BAD_REQUEST`. A chunk is taken only for an open stream with the start request ID.

`format` is 1: IMA ADPCM as in cmf-watch-sdk `adpcm.rs` (`encode_block`), 8 kHz mono. Each `block` is one
self-contained ADPCM block — `predictor:i16` LE, `index:u8` 0–88, then 4-bit codes, low nibble first — of 4 to 120
bytes (3 + n, so 2n samples). A chunk's args are at most 123 bytes, so `block` is at most 120 bytes: 234 samples,
29.25 ms (`audio.adpcm` vectors). At 34 chunks a second a minute of speech is about 2400 chunks, 250 KB.

The blocks are decoded and made into mono 8 kHz PCM16 WAV in memory. Audio is never retained in storage or logged.
Cancellation stops pending work but cannot recall audio already uploaded. The phone reuses the pending or cached result for a repeated `finish`; `cancel`, a new `start` or the phone process ending drops
them.

- **chunk**: no reply, also when the watch's outbox drops one. `seq` counts the blocks the app sent; gaps are allowed
  (each block carries its own state, so a lost one costs only its 29 ms). A chunk with a block under 4 or over 120
  bytes, or an `index` over 88, is `BAD_REQUEST` and drops the open stream. A chunk whose `id` is not the open
  stream's is ignored. A stream is at most 60 s (480000 samples): a chunk that would pass that is `TOO_LARGE` and
  drops the open stream.
- **finish / result**: decodes the open stream (at least 8000 samples, 1 s; fewer is `BAD_REQUEST` and drops it) and
  runs transcription using the provider order configured on the phone. The hosted adapter POSTs
  a multipart WAV file, the selected model, response_format=text and temperature=0
  with bearer authentication to the configured URL. Transcripts are trimmed and answered after record 0 (SPEECH_FINAL) as records of
  1–121 UTF-8 bytes cut on code points, at most 24 records (2904 bytes; the rest is dropped); empty is `OK` with
  `SPEECH_EMPTY` (`audio.transcript` vectors). `401`/`403` is `DENIED`; `413` `TOO_LARGE`; `429`, another status, no
  network or timeout is `UNAVAILABLE`. After the permitted providers have failed, the final error is terminal for that operation. Start a new recording to retry. On success the open stream is dropped and the transcript cached per package and `op` for `result`
  polling.

### `0x60 storage.get`, `0x61 storage.put`, `0x62 storage.delete`

A key/value store per package on the phone, so an app isn't limited to the watch's 4 KiB. No cap: an app reads and
writes only its own keys. A key is 1–16 bytes of `A–Z a–z 0–9 . _ -`; any other key is `BAD_REQUEST` (`storage.keys`
vectors). A key that starts with `_` is its settings page's alone, also `BAD_REQUEST` here ("Phone-only values").

- `storage.get`: args the key. The value as `length:u16`, then the value in chunks of 121 bytes (`storage.get`
  vectors); a key with no value: `OK` with no records.
- `storage.put`: a multi-part request; joined payload `key_len:u8 ‖ key ‖ value`, so a value of up to
  1088 − key_len bytes (`storage.put` vectors). `OK`, no records. Replaces the old value.
- `storage.delete`: args the key. `OK`, no records, also for a key with no value.

Quota: 64 KiB per package, keys and values counted together; a put that would go over it is `TOO_LARGE` and keeps
the old value. Kept in the app's own files, out of backups (iOS Application Support excluded from backup, Android
`noBackupFilesDir`), one file per key. Delete from the Watch clears the package's store; Reset permissions doesn't.

**Settings, from a link or the app's page.** What can't be typed on the watch (a server's address, say) reaches an app's store from
the phone: `fmc://set?app=<package>&key=<key>&value=<text>`, opened by a tap or the camera on a QR code. The
companion shows the app, key and value and saves only on the user's yes, since any page or code can carry such a
link; then it opens the app's page (where headers are set). The app reads it with `storage.get`. Package: 1–32 bytes
of `a–z 0–9 - _ .`; key as above; value 1–512 bytes of UTF-8 without control characters; one of each, else the link
is ignored, and so is a value that looks like a token (`Bearer …` or a JSON Web Token), with a note that a token goes
in Headers. The same keys can be typed on the app's page: it lists, under Settings, every key the app has read and
never written. A watch app that needs a value from the user just reads its key; nothing to declare. iOS only so far.
An app with a settings page of its own ([apps.md](apps.md), "Settings pages") shows that instead, on both platforms.

### `0x51 notify`

The app posts a notification on the phone. Args (`notify` vectors):

```
flags:u8 ‖ title_len:u8 ‖ title ‖ body
```

`flags` bit 0 with sound, bit 1 "find my phone". `title` ≤ 64 bytes, `body` the rest of the message (so title and
body ≤ 121 bytes together), both UTF-8; anything else is `BAD_REQUEST`. An empty title shows the app's name. `OK`, no
records. At most one per 10 s per package; another one sooner is `UNAVAILABLE` (the app tries later).

"Find my phone" is as loud as each phone lets an app be:

- Android: a channel of its own on the alarm stream, high importance, repeating its sound until the user opens the
  shade (`FLAG_INSISTENT`). Do Not Disturb still silences it unless the user lets the channel through.
- iOS: a notification with the default sound, nothing more. Critical alerts need an entitlement Apple grants to
  medical and safety apps, and a backgrounded app can't play its own audio.

Tapping one opens the app's page in the companion.

### `0x80 media.now_playing`, `0x81 media.control`

Android only: the active media session, through `MediaSessionManager.getActiveSessions` with the companion's
notification listener. iOS answers `UNAVAILABLE` to both and `caps` never lists them: an app can't read or drive
another app's player there (MPNowPlayingInfoCenter is the app's own; MPMusicPlayerController only the Music app's
queue).

`media.now_playing`: args none. The session that plays, else the first active one; none: `OK` with no records. One
record (`media` vectors):

```
flags:u8 ‖ position:u16 ‖ duration:u16 ‖ app_len:u8 ‖ app ‖ title_len:u8 ‖ title ‖ artist
```

`flags` bit 0 playing. `position` and `duration` in seconds, `0xFFFF` unknown (a live stream). `app` the player's
label ≤ 24 bytes, `title` ≤ 48, `artist` ≤ 32. Track names are not behind "Show text on the watch".

`media.control`: args `action:u8`: 0 play, 1 pause, 2 play/pause, 3 next, 4 previous; other values `BAD_REQUEST`.
`OK`, no records; no session: `UNAVAILABLE`.

### `0x90 job.set`, `0x91 job.delete`

Background refresh for a widget or page: the app registers a job, and the phone runs its request every N minutes
while the app isn't running, then writes the result to the watch for it with the stub's `PUSH` (cmf-watch-sdk
`docs/widget-push.md`, stub 8 and later): into the app's widget card, or into the blob the app gets as its first
message when it starts. On a stub before 8 the phone runs the job and drops the result (DevLog says so).

`job.set`: a multi-part request; joined payload (`jobs` vectors):

```
job:u8 ‖ minutes:u16 ‖ kind:u8 ‖ target:u8 ‖ spec
```

| Field | |
|---|---|
| `job` | 0–3: up to four jobs per package; a job with the same number replaces the old one |
| `minutes` | how often; under 15 counts as 15, over 1440 as 1440 |
| `kind` | 0 a web request: `spec` is `http.request`'s joined payload (`method ‖ url_len ‖ url ‖ body`); 1 the weather: `spec` is `weather`'s args (`days`, or `days ‖ hours`); 2 the calendar: `spec` is `calendar.events`' args |
| `target` | 0 the widget card (web requests only), 1 the start blob |

What goes to the watch (`push-vectors.json`, made by `tools/push-vectors.py` with the SDK's own `widget_record`):

- blob: the job's records, each as `len:u8 ‖ record`, whole records while they fit the blob's 128 bytes (a web
  job: `code ‖ length` first, then as much of the body as fits); none fits: nothing is pushed. The app reads it
  with `recv` at start, `slot` its own.
- widget: a web job whose answer is 2xx, its body UTF-8: the first line is the card's title (≤ 23 bytes), the rest
  its value (≤ 39 bytes, a second `\n` starts the value's second line). Anything else: nothing is pushed.

One widget and one blob per app: several jobs with the same target replace each other's result. The stub takes one
write per slot and target per 60 s; a `Later` makes the job due again after the wait it names. Same bytes as stored
cost nothing.

Anything else is `BAD_REQUEST`. The job needs the cap its request would (`http:<host>`, `weather`, `calendar`): no
answer yet is `ASK`, denied is `DENIED`, as for the request itself. `OK`, no records. A job's records are exactly
what its request answers (an http job: `code ‖ length`, then the body), with the user's headers and cookies for that
host and "Show text on the watch" as set. A job whose cap is off later doesn't run.

`job.delete`: args `job:u8`. `OK`, no records, also for a number with no job.

The app's page lists its jobs ("Every 30 min: GET api.example.com/rate") with a switch each. Reset permissions and
Delete from the Watch delete them.

`PUSH` itself, from the phone (`Push.swift` / `wire/Push.kt`): `slot ‖ kind ‖ data`, reply `00` ok, `0A ‖ wait:u32`
later, `07` no app in that slot, `01` bad request or a stub before 8, `02` NAND write failed. `kind` 0 takes a v1
record of exactly 64 bytes and, from stub 10, a v2 record of up to 128 (short ones too); an older stub answers `01` to
v2, so the phone reads the stub's version first.

When they run: on Android in the foreground service's loop (`RpcService`, at least once a minute); on iOS in
`RPCListener`'s loop, while the app is in the foreground or woken by BLE (about 10 s). iOS has no BGAppRefreshTask
for them: it wakes the app without the watch's link, and delivering needs that link. A job is due `minutes` after
its last run (success or not); a new or replaced job runs on the next check.

#### Weather's card

The one card the phone writes by itself, with no job: the store's Weather (package `weather`) shows now and the next
three hours (`WeatherCard.swift` / `wire/WeatherCard.kt`; `weather_cards`, `weather_icons` and `columns` in
`push-vectors.json`, their bytes from the SDK's `install.columns_record`). The watch app writes the same card: the
same forecast at the same hour gives the same bytes on both, and the last write wins.

Only when all hold: stub 10 or later, `weather` in one of slots 0–15, that package has the `weather` grant and its OS
permission is on. Else nothing is written, never a v1 text card in its place: it would replace the app's own.

```
FF ‖ 01 ‖ n:u8 ‖ n × (caption[10] ‖ icon:u8 ‖ value[10])        n 1–4; 24, 45, 66 or 87 bytes
```

Both text fields are UTF-8, at most 9 bytes cut at a code point, NUL-padded. The columns are built from the records
`weather` answers (`0x30`):

| Column | Caption | Value and icon from |
|---|---|---|
| first | `Now` | the current record: `temp` (0.1°) rounded to a whole degree, halves away from zero, never `-0`; its `code` |
| up to three more | `HH:00`, 24 h, zero-padded, wraps at midnight | the hourly entries after the one of the hour that contains now: `temp`, `code` |

The value is the integer and `°` (`C2 B0`), no unit; the stub draws its own glyph for it. Weather lets its user pick
°F, and stores that in its own `storage` on the phone: key `unit`, one byte, `01` for Fahrenheit (`00` or no value:
Celsius). With `01` the phone writes °F, F = C × 9/5 + 32: now from the current record's 0.1 °C (in 0.01 °F), an hour
from its entry's whole °C, both rounded as above, so the watch writes the same bytes. Hours count on the phone's
clock: a stale forecast drops the hours that passed, and fewer known hours give fewer columns. No current record:
nothing is written.

`icon` is an index into Weather's package icons (the `WP2W` trailer, ten of them): 0–7 in the order of Weather's
`model::Icon`, then the two night drawings. It is a contract with that package, so it only grows at the end.

Night is bit 7 of an hourly entry's `precip` and nothing else: no other "is daylight" source on either side, or their
bytes would differ. An hourly column takes its own entry's bit. `Now` takes that of the entry that contains now, as
Weather's Now page does; with no such entry (no hours, all passed, the forecast starts later) it is day. Only the
codes of 0 and 1 change at night, to 8 and 9; the other six conditions have one drawing.

| Index | Icon | WMO codes |
|---|---|---|
| 0 | clear | 0 |
| 1 | partly | 1, 2 |
| 2 | cloud | anything not listed here |
| 3 | fog | 45, 48 |
| 4 | drizzle | 51–57 |
| 5 | rain | 61–67, 80–82 |
| 6 | snow | 71–77, 85, 86 |
| 7 | storm | 95–99 |
| 8 | clear at night (moon) | 0, night |
| 9 | partly at night (moon and cloud) | 1, 2, night |

When: once the link is up, then when the hour changes. The same bytes aren't sent twice in a session (a new session
sends once; the stub doesn't write what it already has). After a write the next waits 60 s, after a `Later` the time it
names; with no forecast or a refused push it is tried again in 5 min.

### `0xB0`–`0xB4` Home (HomeKit)

iOS only: Apple Home has no web API, and only an app with the HomeKit entitlement reads or changes it, through
`HMHomeManager`. Android answers `UNAVAILABLE` to all five and `caps` never lists them. Only the primary home is
served (the first one when none is primary).

**When the phone can.** iOS lets an app read and change accessories only while it is in the foreground: in the
background HomeKit refuses accessory reads and writes (`HMError` 80, "Handler does not support background access").
What it still gives a backgrounded app is unverified; see "Home in the background" below. So every reply starts with
a head record saying whether the phone is **live** (the companion on screen: values read now, writes go through at
once). Not live:

- `home.rooms`, `home.controls`, `home.scenes` answer from what HomeKit last told the phone (values marked
  not fresh); with nothing loaded yet, `OPEN_PHONE`.
- `home.set`, `home.scene` try the write; refused for the background, they answer `OPEN_PHONE` and post a
  notification on the phone ("Turn on Floor Lamp", "From your watch. Tap to do it now."), which does the write when tapped, within 2
  minutes, without asking again. The CMF watch shows that notification too, but a tap there can't open the phone app.

Head record, the first record of every `OK` answer of these methods (`home` vectors):

```
flags:u8 ‖ count:u8
```

`flags` bit 0 live, bit 1 the phone shows temperatures in °F (its region's), bit 2 names hidden ("Show text on the
watch" is off for this package). `count` how many records follow.

Ids are `u16`s the phone gives every room, control and scene, kept on the phone (the same across restarts while
the thing lives; a new one never reuses an old id). Names are UTF-8, cut as below, empty with bit 2: the watch then
shows the type and a number ("Light 2"). **Room and accessory names are personal**: anyone near enough to the
watch's Bluetooth can read them, as calendar titles (see "Personal data"), so they come only with "Show text on the
watch" on.

#### `0xB0 home.rooms`

Args none. After the head, one record per room that has a control (at most 31), in Home's order, then the home's
default room when a control is in it:

```
room:u16 ‖ count:u8 ‖ on:u8 ‖ name
```

`count` its controls, `on` how many of its lights, switches, outlets and fans are on now (as known), `name` ≤ 24
bytes.

#### `0xB1 home.controls`

Args `room:u16`. After the head, one record per control in that room (at most 31): a **control** is one service of an
accessory, so a fan with a light is two. A room it doesn't know: the head with `count` 0.

```
id:u16 ‖ type:u8 ‖ flags:u8 ‖ level:i16 ‖ now:i16 ‖ min:i16 ‖ max:i16 ‖ step:u8 ‖ state:u8 ‖ name
```

| `type` | | `level` | `now` | `state` |
|---|---|---|---|---|
| 1 light | power, brightness | brightness % | — | — |
| 2 switch, 3 outlet | power | — | — | outlet: 1 in use |
| 4 fan | power, speed | speed % | — | — |
| 5 thermostat | target temperature | target, 0.1 °C | current, 0.1 °C | 0 off, 1 heating, 2 cooling |
| 6 lock | secured | — | — | 0 unsecured, 1 secured, 2 jammed, 3 unknown |
| 7 garage door | open | — | — | 0 open, 1 closed, 2 opening, 3 closing, 4 stopped |
| 8 door, 9 window, 10 blind | open, position | target position % | current position % | 0 closing, 1 opening, 2 stopped |
| 11 temperature | read only | — | 0.1 °C | — |
| 12 humidity | read only | — | % | — |
| 13 contact, 14 motion, 15 leak, 16 smoke | read only | — | — | — |

`flags`: bit 0 on (power on; a lock secured; a garage door, door, window or blind open; a contact open, motion,
a leak or smoke detected), bit 1 not reachable, bit 2 secure (a write needs the watch's confirm and `home.secure`),
bit 3 has a level (`level`, `min`, `max`, `step` in `level`'s unit; else all 0), bit 4 value not known, bit 5 can be
switched (`home.set` what 0), bit 6 needs attention (jammed, obstructed). `name` ≤ 32 bytes. A thermostat's `level`
and `now` are always °C: the watch converts with head bit 1. Fresh: live, the phone reads every value first (at most
3 s; what doesn't answer keeps its last value with bit 4 if it has none).

#### `0xB2 home.scenes`

Args none. After the head, the home's scenes (at most 31), in Home's order:

```
id:u16 ‖ flags:u8 ‖ name
```

`flags` bit 2 secure (it locks, unlocks or opens something), `name` ≤ 32 bytes.

#### `0xB3 home.set`

Args `id:u16 ‖ what:u8 ‖ value:i16 ‖ confirm:u8`. `what` 0 switches it (`value` 1 on, secured or open; 0 off,
unsecured or closed), 1 sets the level (`value` in `level`'s unit, clamped to its range and step). `confirm` 1 when the
watch asked the user first; a secure control without it, an unknown id, a `what` the control hasn't: `BAD_REQUEST`. A
secure control also needs `home.secure` (`ASK`, `DENIED` as any cap).

`OK`: the head, then the control's record as it is now. `OPEN_PHONE`: not done, waiting for a tap on the phone.
`UNAVAILABLE`: HomeKit said it didn't happen (not reachable, refused). `UNKNOWN`: HomeKit didn't answer within 5 s, so
it may still happen. The watch never repeats a write by itself after `UNKNOWN` or no answer at all.

#### `0xB4 home.scene`

Args `id:u16 ‖ confirm:u8`. Runs the scene. Statuses as `home.set`; a secure scene needs `confirm` and
`home.secure`. `OK`: the head alone.

#### Home in the background

The developer log (Settings, Developer) records every Home call with whether the companion was in the foreground
or background and HomeKit's error code, never names. Until that has been read on a real phone with the companion in
the background, this section's "refused in the background" comes from other developers' reports (iMCP issue 317,
Apple Developer Forums 779354), not our own test.

### `0x70 phone.battery`

Args: none. No cap. One record (`battery` vectors):

```
level:u8 ‖ flags:u8
```

`level` 0–100 %, `flags` bit 0 plugged in (charging or full). The phone doesn't know its level (the iOS simulator):
`UNAVAILABLE`.

### `0x50 notifications`

Android only; iOS answers `UNAVAILABLE`. Args: `limit:u8`, 1–10. Records, newest first (`notifications` vectors):

```
age:u16 ‖ flags:u8 ‖ app_len:u8 ‖ app ‖ text
```

The notifications shown now, without ongoing ones (music, navigation) and the companion's own. `age` minutes since
posted, `flags` bit 2 text hidden, `app` the app's label ≤ 24 bytes, `text` "title: text" ≤ 64 bytes, empty with
bit 2.

## Personal data

Calendar titles, notification text and location are what the SDK says never to send: K is readable by any BLE
client, so anyone in range can read them off the air.

- Titles and notification text: off by default (bit 2, empty text); the per-package "Show text on the watch" switch
  turns them on, with a line saying others nearby could read them.
- Location: only 0.1° and the locality, and only after the user allowed `location` for that package, with the same
  line on the permission screen.
- Audio and transcripts (`audio.transcribe`): the app's recorded speech goes over the channel to the companion, which
  transcribes it using the phone's speech recognizer by default or a hosted service when configured and permitted. The
  transcript travels back over the same channel, and any saved notes are stored via generic `documents.*` in the
  user-chosen folder. Developer logs contain RPC status and provider tag (`[system]` or `[hosted]`) only.
  Before public release, resolve whether this Bluetooth link is acceptable for recorded speech and transcripts, and
  verify locked-screen recording, the advertised maximum hold, and folder recovery on a real Watch Pro 2 paired with
  both Android and iOS.
- Home: room, accessory and scene names behind the same switch; ids, types and values always (they say only
- Never sent: event locations, attendees, notes; notification senders' details beyond the text; precise coordinates.

A real fix needs a key the watch and phone share that does not leave over the air; out of scope here.


### `0xA0–0xA5` `documents.*` (scoped folder documents)

Operations `0xA0` (`documents.list`), `0xA1` (`documents.read`), `0xA2` (`documents.create`),
`0xA3` (`documents.write`), `0xA4` (`documents.append`), and `0xA5` (`documents.delete`)
are gated on the `documents` grant and a user-selected folder per package.
Only direct-child `.md`, `.markdown`, or `.txt` files with valid UTF-8 content up to 64 KiB are visible.
Opaque 16-byte document IDs are bound by the companion to backend files; watch requests never supply file paths.

- `0xA0 documents.list`: `[offset:u32le, snapshot:u32le]`. `snapshot == 0` scans the folder and
  returns `[total:u32le, snapshot:u32le]` followed by up to 15 entry records
  `[id:16, rev:u32le, name_len:u8, name, preview_len:u8, preview]`. Non-zero `snapshot`
  pages an existing snapshot (or returns `CONFLICT` if invalidated).
- `0xA1 documents.read`: `[id:16, byte_offset:u32le]`. Record 0 is
  `[more:u8, actual_offset:u32le, rev:u32le]`; subsequent records contain up to 2400 bytes
  of UTF-8 text in chunks of at most 120 bytes aligned to UTF-8 code-point boundaries.
- `0xA2 documents.create`: `[op:16, name_len:u8, name]`. Idempotent on `op`; returns
  `[pending:u8, id:16, rev:u32le, name_len:u8, name]`.
- `0xA3 documents.write` / `0xA4 documents.append`: multi-part `[op:16, id:16, expected_rev:u32le, content]`.
  Revision-checked (`CONFLICT` on mismatch), journaled for idempotent retries on `op`.
- `0xA5 documents.delete`: `[op:16, id:16, expected_rev:u32le]`. Revision-checked and idempotent on `op`.
  Failure retains the visible note and offers retry. Recovery metadata records a
  tombstone before deletion so export retries cannot resurrect deleted notes.

Missing/revoked folders, removed files, invalid text and provider errors return
`UNAVAILABLE`; malformed arguments return `BAD_REQUEST`. Old companions reject
these operations. Text windows use the same indexed reply framing and pacing as
transcripts, but are independent of the recording session.
