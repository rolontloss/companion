import SwiftUI

/// Zeron's welcome page (mark, title, tagline, capsule buttons) around a grouped section for the fields.
/// A List, not a ScrollView: a TextField in a ScrollView loops layout on iOS 27.
struct SignInView: View {
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    Badge(side: 64) { Image(systemName: "applewatch").font(.system(size: 30, weight: .medium)) }
                        .padding(.bottom, 14)
                    Text("Sign in to FMC").font(.title.weight(.semibold))
                    Text("Your fmc.tools account, for watch faces on your watch.")
                        .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .plainRow()
            }
            Section {
                TextField("Email", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
            } footer: {
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.fmcDanger)
                }
            }
            Section {
                VStack(spacing: 12) {
                    Button {
                        run { try await account.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password) }
                    } label: {
                        if busy { ProgressView().tint(.fmcOnAccent) } else { Text("Sign in") }
                    }
                    .buttonStyle(.primary)
                    .disabled(busy || email.isEmpty || password.isEmpty)

                    if !account.providers.isEmpty {
                        HStack {
                            VStack { Divider() }
                            Text("or").font(.subheadline).foregroundStyle(.secondary)
                            VStack { Divider() }
                        }
                        .padding(.vertical, 4)
                        // Apple first, as 4.8 wants it offered alongside, and black/white as the HIG asks.
                        ForEach(account.providers.sorted { $0.name == "apple" && $1.name != "apple" }) { p in
                            let apple = p.name == "apple"
                            let button = Button {
                                run { try await account.signIn(with: p) }
                            } label: {
                                Label("Continue with \(p.displayName)", systemImage: apple ? "apple.logo" : "g.circle.fill")
                            }
                            .disabled(busy)
                            if apple { button.buttonStyle(.primary) } else { button.buttonStyle(.secondary) }
                        }
                    }

                    Link("No account? Sign up at fmc.tools", destination: Account.signUp)
                        .font(.subheadline)
                        .padding(.top, 8)
                }
                .plainRow()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await account.loadProviders() }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            busy = true
            defer { busy = false }
            do {
                try await action()
                dismiss()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}


struct DeleteAccountButton: View {
    @Environment(Account.self) private var account
    @State private var asking = false
    @State private var error: String?

    var body: some View {
        Button("Delete account", role: .destructive) { asking = true }
            .confirmationDialog("Delete your FMC account?", isPresented: $asking, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) {
                    Task {
                        do { try await account.deleteAccount() } catch { self.error = error.localizedDescription }
                    }
                }
            } message: {
                Text("This removes your account and profile on fmc.tools. It can't be undone.")
            }
            .alert("Couldn't delete the account", isPresented: .constant(error != nil)) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
    }
}

