# FMC Companion for iPhone: how it is built

## The goal, in the owner's words

> "how would you redo the iphone FMC companion app?"
>
> "okay yes and what about how the app works can we incorprate some sort of knon startdard in how the app is put
> together as if it came from Apple themselves"
>
> "okay make a new convo for this cause I want to build everything you said"

Everything below serves that: the app does what the watch can do, shows it the way an Apple app would, and is put
together the way Apple builds its own sample apps. When a platform rule gets in the way of what a person sees, we
work around the rule; the screen doesn't change to suit it.

## What the app does

1. **The watch says what it can do.** From stub 73 the watch answers CAPS with its app slots, page slots, order table
   length, features and firmware build (cmf-watch-sdk `fw/wp2-core/src/caps.rs`, `docs/capabilities.md`). The app
   draws what the watch reports. An older stub gets the rules the app used before, and those rules live in one place:
   `Capabilities.derived(stub:model:)` in WireKit. No screen compares a stub number.
2. **Fast connect.** From stub 73 LIST returns every used slot with its package CRC, up to 24 a reply. The app keeps
   the headers it read in SwiftData and sends INFO only for a slot whose CRC changed. On a Watch 3 Pro with 34 apps and
   nothing changed, the app list takes 2 LIST requests and one INFO (the App Loader); stub 72 took 129 INFO requests.
3. **One model of the watch.** `Watch` (Observation, main actor) holds the connection, capabilities, apps, pages,
   faces, firmware state and the problems list. `WatchSession` (an actor) owns every Bluetooth conversation, one at a
   time. Tabs read `Watch`; they don't read the watch themselves.
4. **Settings pages come from the build.** A nightly build carries the settings pages of the apps commit it was built
   with (`SettingsPages/` in the bundle, filled at build time) and asks GitHub only for that same commit, never a
   moving branch. A release build reads fmctools/apps main, as before.
5. **Tabs by what you do:** Watch, Apps, Faces, Settings. Directions lives on the Vela Nav app's page.
   Apps is the Store, laid out as the App Store and the Watch app do: the watch's own apps on an On Your Watch shelf
   at the top (its title opens the full list to order, delete and answer requests), category pills under the title,
   a featured carousel, updates, New, Popular, Browse Categories tiles, a shelf per category, Recently Updated, then
   every app. Each category has its own page. Shelf titles carry a chevron, buttons are the App Store's grey pills. Owned apps say Open, others Get; an install shows its ring on the shelf.
   An icon zooms into its page (iOS 18). The last store read is saved, so the Store opens at once and offline.
6. **Nightly versus release.** The Watch tab says which nightly kit the watch runs (its CAPS build id, else its stub
   and App Loader) and which kit this phone build was made for, and shows a problem with a fix when they differ.

## Standards

| Area | Standard | Where we read it |
|---|---|---|
| Screens | Apple Human Interface Guidelines, iOS | developer.apple.com/design/human-interface-guidelines (text via `tutorials/data/design/human-interface-guidelines/<page>.json`) |
| Names and code | Swift API Design Guidelines | swift.org/documentation/api-design-guidelines |
| Data flow | Observation (`@Observable`, `@Environment(Type.self)`), Swift concurrency (an `actor` for Bluetooth), SwiftData for the cache | Apple's "Migrating from ObservableObject to Observable", SwiftData docs |
| Layout | A shared package plus feature folders and a thin app target, as Backyard Birds and Food Truck | github.com/apple/sample-backyard-birds, github.com/apple/sample-food-truck |
| System features | App Intents and App Shortcuts, WidgetKit, ActivityKit | Apple's docs for each |

### Screen rules (HIG)

Every screen meets these. The HIG page each comes from is in brackets.

- Four tabs, one word each, filled SF Symbols; no tab is ever hidden or disabled, and an empty one says why and what
  to do [tab-bars].
- Tab roots use a large title of 15 characters or fewer, never the app name [toolbars].
- Lists are inset grouped with the system grouped backgrounds [lists-and-tables].
- Going deeper is a push. A short task tied to the screen is a sheet with Cancel on the left and the action on the
  right. Nothing stacks [sheets].
- SF Symbols for every icon; the slash variant means unavailable [sf-symbols].
- System text styles only, so Dynamic Type works up to the largest accessibility size; rows stack at those sizes
  [typography].
- Hit targets at least 44 by 44 points [accessibility].
- Semantic and system colors, asset colors with light, dark and high contrast variants; no in-app appearance switch
  [color, dark-mode].
- A state is never told by color alone: symbol, text and color together [accessibility].
- Problems show inline, next to what they affect, each with a one-tap fix that shows its own progress. Alerts only for
  rare, irreversible choices [alerts, feedback].
- Known-length work shows determinate progress with specific words; something is on screen at once (cached data or
  placeholders) [progress-indicators, loading].
- Every icon-only control has a VoiceOver label; installs and disconnects are announced [accessibility].
- Every swipe or long press has a visible button or menu with the same action [gestures].

### Code rules (Swift API Design Guidelines)

- Clarity at the point of use. Names read as English phrases at the call site (`watch.install(app)`,
  `capabilities.features.contains(.pages)`), with no abbreviations.
- Types and protocols are nouns; methods with side effects are verbs (`refresh()`), those without read as nouns
  (`problems`).
- Document every declaration with a summary line.
- One primary type per file, the file named after it (`Watch.swift`, `WatchSession.swift`); extensions by concern as
  `Type+Concern.swift`.

## How it is put together

```
ios/
  DESIGN.md                this file
  project.yml              xcodegen: the app, the widget extension, the tests
  WireKit/                 the shared package: wire format, capabilities, install, RPC. No UIKit. Tested with
                           `swift test` on the Mac; its JSON vectors are read by the Android app too.
  App/                     the app target
    FMCCompanionApp.swift  the entry point: builds Watch, Account, Catalog and the SwiftData container
    RootView.swift         the tab bar
    Model/                 Watch, WatchSession, WatchCache (SwiftData), Problem, BuildInfo, Account
    Watch/                 the Watch tab: the watch now, its problems with fixes, faces, pages, widgets
    Apps/                  the Apps tab: the Store with On Your Watch on top, app pages, settings pages, Directions
    Faces/                 the Faces tab: the fmc.tools catalog, figOS faces, face install
    Settings/              the Settings tab: account, firmware, ringtone, notification icons, rescue, developer
    Services/              what runs without a screen: the Bluetooth link, the RPC listener, phone services for
                           watch apps, Home, documents, navigation for Vela Nav
    Intents/               App Intents and App Shortcuts
    Shared/                compiled into the app and the widget extension: the install Live Activity's attributes
                           and the snapshot the widgets read
    Router.swift           the selected tab and each tab's path: a problem's fix or a notification moves it
    Widgets/               the watch's own widget pictures (a folder in the bundle; Android reads it too)
  SystemWidgets/           the widget extension: the watch widget and the install Live Activity
  AppTests/                the app's unit tests
  scripts/build-info.py    the build phase that writes BuildInfo.json and SettingsPages/
```

### Data flow

```
 WatchSession (actor)  ── one Bluetooth conversation at a time: read, install, faces, pages, RPC listener turns
        │
        ▼
 Watch (@Observable, @MainActor)  ── phase, capabilities, apps, pages, faces, firmware, problems
        │            │
        │            └─ WatchCache (SwiftData, in the app's container): app headers by watch and slot,
        │               capabilities, faces, last read; read at launch so the lists are there before Bluetooth is
        ▼
 Tabs (SwiftUI)  ── read Watch from the environment; a button calls a Watch method, never Bluetooth
        │
        └─ WidgetSnapshot (shared keychain group) ── what the widgets show while the app is closed
```

- `Watch.refresh()` reads the watch through `WatchSession`: stub, CAPS, LIST, INFO only for changed slots, the loader.
  The lists keep their rows while it runs.
- `Watch.problems` is computed from what was read: a firmware or App Loader update, a nightly kit that doesn't match
  this build, no connection, Bluetooth off, a full watch. Each problem has one fix the Watch tab runs with a tap.
- The cache is an optimization, never the truth: a connect always asks the watch, and a slot whose CRC differs is read
  again.

### System features

- **App Intents.** Install app, Remove app, Show face, Check watch. Watch apps and faces are `AppEntity` types whose
  queries read the cached list, so Shortcuts can offer them while the watch is away. The intents run in the app
  process, where the Bluetooth link lives (`openAppWhenRun` on iOS 17 and 18). `FMCShortcuts` lists them for Siri,
  every phrase with the app name.
- **Widgets.** One watch widget (small and medium, Home Screen and Lock Screen): connected or not, the face, apps
  used of slots, and the first problem. It reads `WidgetSnapshot` from the keychain group the app and the extension
  share; the app reloads the widgets after each read.
- **Live Activity.** An app or firmware install on the watch shows progress on the Lock Screen and in the Dynamic
  Island, and ends when the install does.
- **AccessorySetupKit: not used.** It needs iOS 18 (this app supports iOS 17), and once an app adopts it, CoreBluetooth
  only returns accessories paired through its picker. This app doesn't pair the watch: Nothing X does, and the app
  rides the link Nothing X holds (`retrieveConnectedPeripherals` on FFF0). Adopting it would hide the watch from the
  app. Checked in Apple's AccessorySetupKit docs and WWDC24 session 10203.

## Building

- `xcodegen generate` in `ios/` after adding or moving a file; the project is committed so `xcodebuild` works without
  it.
- The app and the extension share a keychain group, `$(AppIdentifierPrefix)$(APP_BUNDLE_ID).shared`, not an App
  Group: a keychain group within the team needs nothing registered on the developer portal, and an App Group must be
  created there by hand (the App Store Connect API can't), which a command-line nightly build can't do. The app's own
  group is listed first, so its other keychain items stay its own. A build under another bundle id (the private
  nightly's own bundle id) passes `APP_BUNDLE_ID` only; every target follows it, the extension as
  `$(APP_BUNDLE_ID).widgets`. Automatic signing from the command line needs the App Store Connect key
  (`-authenticationKeyPath`, `-authenticationKeyID`, `-authenticationKeyIssuerID`) to make the extension's profile.
- Nightly: `FMC_NIGHTLY` plus `FMC_KIT_JSON` (the kit's `KIT.json`) and `FMC_APPS_DIR` (the apps checkout of the same
  night). The build phase writes `BuildInfo.json` and copies each app's `settings.html` into `SettingsPages/`.

## Android

The Android app shares WireKit's JSON vectors, including `capabilities-vectors.json`. To match this app it needs:
`Capabilities` and `readAppList` in `wire/` (port of `Capabilities.swift`, tested against the same vectors), the
per-slot loops in `Loader.kt` and `Install.kt` moved to LIST from stub 73, a Room cache of headers by watch and slot,
and its stub-number gates moved to `capabilities.features`.
