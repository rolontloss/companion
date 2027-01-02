import SwiftUI
import WireKit

/// The Settings tab: the watch's firmware and its Watch 3 Pro settings, help for a stuck watch, this build, and the
/// FMC account.
struct SettingsView: View {
    @Environment(Account.self) private var account
    @Environment(Watch.self) private var watch
    @Environment(Router.self) private var router

    /// Why the Firmware row is off, nil when it is on: updates are read for the watch on the line.
    private var firmwareUnavailable: String? {
        watch.isConnected ? nil : String(localized: "Connect the watch to see updates")
    }

    /// Why the Ringtone row is off, nil when it is on: it works on a Watch 3 Pro with the patched firmware.
    private var ringtoneUnavailable: String? {
        if watch.device != "watch_3_pro" { return String(localized: "Only on the Watch 3 Pro") }
        if watch.loader == nil { return String(localized: watch.isConnected ? "Needs the patched firmware" : "Connect the watch first") }
        return nil
    }

    /// Why the Notification Icons row is off, nil when it is on.
    private var iconsUnavailable: String? {
        if watch.device != "watch_3_pro" { return String(localized: "Only on the Watch 3 Pro") }
        if !watch.isConnected { return String(localized: "Connect the watch first") }
        return nil
    }

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.settingsPath) {
            List {
                Section("Watch") {
                    NavigationLink(value: Router.SettingsRoute.firmware) {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "cpu.fill", color: .gray)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Firmware")
                                // an update under way goes on off the page: the row says where it is
                                if let status = FirmwareModel.shared.status(watch.loader) ?? firmwareUnavailable {
                                    Text(status).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            CountBadge(count: FirmwareModel.shared.updates(watch.loader))
                        }
                    }
                    .disabled(firmwareUnavailable != nil && FirmwareModel.shared.update == nil)
                    row(.ringtone, "Ringtone", symbol: "bell.fill", color: .orange, unavailable: ringtoneUnavailable)
                    row(.notificationIcons, "Notification Icons", symbol: "app.badge.fill", color: .purple, unavailable: iconsUnavailable)
                    // reachable without a connected watch: it is for one that can't connect
                    row(.rescue, "Rescue a stuck watch", symbol: "cross.case.fill", color: .red)
                }
                Section {
                    // the app's own page in Settings has the per-app Language picker
                    Link(destination: URL(string: UIApplication.openSettingsURLString)!) {
                        HStack(spacing: 12) {
                            SettingsIcon(symbol: "globe", color: .blue)
                            Text("Language")
                            Spacer()
                            Text(Locale.current.localizedString(forLanguageCode: Locale.current.language.languageCode?.identifier ?? "")?.localizedCapitalized ?? "")
                                .foregroundStyle(.secondary)
                            Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    .tint(.primary)
                    row(.developer, "Developer", symbol: "hammer.fill", color: .gray)
                }
                if watch.build.nightly { BuildSection(build: watch.build) }
                Section("FMC account") {
                    if let user = account.user {
                        HStack(spacing: 14) {
                            AsyncImage(url: user.avatarURL) { $0.resizable().scaledToFill() } placeholder: {
                                Image(systemName: "person.fill").font(.title3).foregroundStyle(Color.fmcOnAccent)
                            }
                            .frame(width: 44, height: 44)
                            .background(Color.fmcAccent)
                            .clipShape(.circle)
                            .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.name.isEmpty ? "Signed in" : user.name).font(.body.weight(.semibold))
                                Text(user.email).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        Button("Sign out") { account.signOut() }
                        DeleteAccountButton()
                    } else {
                        NavigationLink(value: Router.SettingsRoute.signIn) {
                            Label("Sign in", systemImage: "person.crop.circle")
                        }
                    }
                }
                NightlySection { router.settingsPath.append(.signIn) }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: Router.SettingsRoute.self) { route in
                switch route {
                case .firmware: FirmwareView()
                case .ringtone: RingtoneView()
                case .notificationIcons: NotificationIconsView()
                case .rescue: RescueView()
                case .developer: DeveloperView()
                case .wakeProbe:
                    #if DEBUG
                    WakeProbeView()
                    #else
                    EmptyView()
                    #endif
                case .signIn: SignInView()
                }
            }
        }
    }

    /// A row that pushes `route`; `unavailable` turns it off and says why under its name.
    private func row(_ route: Router.SettingsRoute, _ title: LocalizedStringKey, symbol: String, color: Color,
                     unavailable: String? = nil) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 12) {
                SettingsIcon(symbol: symbol, color: unavailable == nil ? color : .gray)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    if let unavailable {
                        Text(unavailable).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .disabled(unavailable != nil)
    }
}

/// What this nightly build was made from: the kit, the apps commit its settings pages come from, the companion commit.
private struct BuildSection: View {
    let build: BuildInfo

    var body: some View {
        Section {
            LabeledContent("Built", value: (build.built ?? executableDate)?.formatted(date: .abbreviated, time: .shortened) ?? "")
            if let kit = build.kit {
                LabeledContent("Firmware kit", value: String(localized: "\(kit.date), stub \(kit.stub)"))
                LabeledContent("SDK", value: BuildInfo.short(kit.sdkCommit) ?? "")
            }
            if let apps = BuildInfo.short(build.appsCommit) { LabeledContent("Apps", value: apps) }
            if let companion = BuildInfo.short(build.companionCommit) { LabeledContent("Companion", value: companion) }
        } header: {
            Text("Nightly build")
        } footer: {
            if let apps = BuildInfo.short(build.appsCommit) {
                Text("Settings pages come from apps commit \(apps), the one this build was made with.")
            } else {
                Text("Settings pages come from the nightly apps branch.")
            }
        }
        .monospacedDigit()
    }

    /// When this copy of the app was built, for a build without BuildInfo.json: its executable's date.
    private var executableDate: Date? {
        guard let url = Bundle.main.executableURL else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}
