import SwiftUI

/// Nightly builds: firmware drafts, which the server lists to accounts that asked for them (`User.nightly`).
struct NightlySection: View {
    @Environment(Account.self) private var account
    let signIn: () -> Void
    @State private var asking = false
    /// Where the switch is going, until the server and the firmware check have answered.
    @State private var target: Bool?
    @State private var error: String?

    var body: some View {
        Section {
            if let user = account.user {
                Toggle("Nightly builds", isOn: Binding { asking || (target ?? user.nightly) } set: { on in
                    if on { asking = true } else { set(false) }
                })
                .disabled(user.isModerator || target != nil)
                .alert("Turn on nightly builds?", isPresented: $asking) {
                    Button("Turn on", role: .destructive) { set(true) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Nightly builds are made automatically and are usually checked only in the emulator. They can brick your watch. Install them at your own risk.")
                }
            } else {
                Button(action: signIn) {
                    LabeledContent("Nightly builds") {
                        HStack {
                            Text("Sign in")
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                }
                .tint(.primary)
            }
        } footer: {
            if account.user == nil {
                Text("Firmware before its release, listed as drafts. It needs an FMC account: sign in to turn it on.")
            } else if account.user?.isModerator == true {
                Text("You're a moderator, so you always get nightly builds.")
            } else {
                Text("Firmware before its release, listed as drafts on the Firmware page. Nothing installs by itself.")
            }
        }
        .alert("Couldn't change nightly builds", isPresented: Binding { error != nil } set: { if !$0 { error = nil } }) {
            Button("OK") {}
        } message: {
            Text(error ?? "")
        }
    }

    private func set(_ on: Bool) {
        target = on
        Task {
            defer { target = nil }
            do { try await FirmwareModel.shared.setNightly(on, account) } catch { self.error = error.localizedDescription }
        }
    }
}

