import SwiftUI

/// Back up and sync (docs/supabase-migration-plan.md P3c): her account, the backup's state, the
/// Apple Health switch, and leaving (stop syncing, sign out, delete account; D5, D10, D14). Only in
/// builds with a backend (debug against the dev project until P5); release builds don't show it.
/// The wording is a draft awaiting the owner's sign-off.
struct BackupSyncView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.keelTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private enum Form: Equatable { case signIn, createAccount }

    @State private var form: Form = .signIn
    @State private var email = ""
    @State private var password = ""
    @State private var working = false
    @State private var message: String?
    @State private var confirmSent: String?
    @State private var asking: Question?

    private enum Question: Identifiable {
        case stopSyncing, signOut(unsent: Int), deleteAccount
        var id: String {
            switch self {
            case .stopSyncing: "stop"
            case .signOut: "signOut"
            case .deleteAccount: "delete"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ScreenHeader(title: "Back up and sync", titleSize: 28) { dismiss() }
                switch env.sync.mode {
                case .localOnly: intro
                case .connecting: account
                case .uploading, .syncing, .paused: signedIn
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .background(theme.background.ignoresSafeArea())
        .keelFeatureScreen()
        .alert(item: $asking) { question in alert(for: question) }
    }

    // MARK: Local-only

    private var intro: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keep a copy of your entries in a Keel account. If you lose this phone, or use another one, your entries come with you.")
                .font(KeelFont.bodyLarge).foregroundStyle(theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Text("They stay on this phone too, and you can stop at any time.")
                .font(KeelFont.body).foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            KeelPrimaryButton("Back up and sync") {
                env.sync.chooseToSync()
            }
            .padding(.top, Spacing.xs)
        }
    }

    // MARK: Signing in

    private var account: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let sent = confirmSent {
                Text("Check your email")
                    .font(KeelFont.serif(22)).foregroundStyle(theme.text)
                Text("We've sent a link to \(sent). Open it to confirm your address, then come back and sign in.")
                    .font(KeelFont.body).foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                KeelPrimaryButton("Sign in") {
                    confirmSent = nil
                    form = .signIn
                }
            } else {
                KeelSegmented(options: ["Sign in", "Create an account"],
                              selection: Binding(get: { form == .signIn ? 0 : 1 },
                                                 set: { form = $0 == 0 ? .signIn : .createAccount; message = nil }))
                KeelTextField(label: "Email", placeholder: "you@example.com", text: $email,
                              keyboard: .emailAddress, textContentType: .emailAddress)
                KeelTextField(label: "Password", text: $password, isSecure: true,
                              textContentType: form == .signIn ? .password : .newPassword)
                if let message {
                    Text(message).font(KeelFont.caption).foregroundStyle(theme.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
                KeelPrimaryButton(form == .signIn ? "Sign in" : "Create account",
                                  isEnabled: !working && email.contains("@") && !password.isEmpty) {
                    Task { await submit() }
                }
            }
            KeelSecondaryButton("Not now") {
                env.sync.cancelConnecting()
                confirmSent = nil
                message = nil
            }
        }
    }

    private func submit() async {
        guard let account = env.account() else { return }
        working = true
        message = nil
        defer { working = false }
        let address = email.trimmingCharacters(in: .whitespaces)
        do {
            switch form {
            case .signIn:
                let id = try await account.signIn(email: address, password: password)
                password = ""
                env.sync.signedIn(account: id)
                env.requestSync()
            case .createAccount:
                switch try await account.signUp(email: address, password: password) {
                case .signedIn(let id):
                    password = ""
                    env.sync.signedIn(account: id)
                    env.requestSync()
                case .confirmEmail:
                    password = ""
                    confirmSent = address
                }
            }
        } catch SyncError.offline {
            message = "Keel couldn't reach the server. Check your connection and try again."
        } catch {
            message = form == .signIn
                ? "That email and password don't match an account, or the address isn't confirmed yet."
                : "Keel couldn't make your account just now. Try again in a moment."
        }
    }

    // MARK: Signed in

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text(statusTitle).font(KeelFont.serif(22)).foregroundStyle(theme.text)
                Text(statusDetail).font(KeelFont.body).foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            KeelSecondaryButton("Back up now") { env.requestSync() }

            VStack(alignment: .leading, spacing: 8) {
                group("Apple Health") {
                    HStack(spacing: 12) {
                        Image(systemName: "heart.text.square").font(.system(size: 16)).foregroundStyle(theme.accent).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Back up Apple Health data").font(KeelFont.body).foregroundStyle(theme.text)
                            Text("A copy of what Keel reads from Apple Health").font(KeelFont.caption).foregroundStyle(theme.muted)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { env.sync.healthUploadOn },
                                                 set: { env.sync.setHealthUpload($0); Haptics.selection(); env.requestSync() }))
                            .labelsHidden().tint(theme.accent)
                    }.padding(14)
                }
                Text("This is kept apart from your entries. You can turn it off at any time, and the copy in your account is deleted.")
                    .font(KeelFont.caption).foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            if let message {
                Text(message).font(KeelFont.caption).foregroundStyle(theme.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }

            group("Your account") {
                actionRow("Stop syncing", "Delete your account and its copy. Everything stays on this phone.") {
                    asking = .stopSyncing
                }
                Divider().background(theme.border)
                actionRow("Sign out", "Remove your entries from this phone. They stay in your account.") {
                    asking = .signOut(unsent: env.sync.unsentCount)
                }
                Divider().background(theme.border)
                actionRow("Delete account", "Delete your account, its copy and everything on this phone.") {
                    asking = .deleteAccount
                }
            }
        }
    }

    private var statusTitle: String {
        switch env.sync.mode {
        case .syncing: "Backed up"
        case .paused: "Backup is paused"
        default: "Backing up your entries"
        }
    }

    private var statusDetail: String {
        switch env.sync.mode {
        case .paused:
            return "Your entries are safe on this phone, and back up again when it resumes."
        case .syncing:
            guard let last = env.sync.lastSyncedAt else { return "Your entries are in your account." }
            return "Last backed up \(last.formatted(date: .abbreviated, time: .shortened))."
        default:
            return "This can take a little while. You can keep using Keel."
        }
    }

    private func alert(for question: Question) -> Alert {
        switch question {
        case .stopSyncing:
            return Alert(title: Text("Stop syncing?"),
                         message: Text("This deletes your Keel account and the copy in it. Everything stays on this phone."),
                         primaryButton: .destructive(Text("Stop syncing")) { leave { try await env.sync.stopSyncing() } },
                         secondaryButton: .cancel())
        case .signOut(let unsent):
            let text = unsent > 0
                ? "Some changes haven't backed up yet. If you sign out now, they'll be lost."
                : "Your entries leave this phone. They're safe in your account, and come back when you sign in again."
            return Alert(title: Text("Sign out?"), message: Text(text),
                         primaryButton: .destructive(Text(unsent > 0 ? "Sign out anyway" : "Sign out")) {
                             _ = env.sync.signOut(confirmingLoss: true, erase: env.eraseAllData)
                             Task { await env.account()?.signOut() }
                         },
                         secondaryButton: .cancel())
        case .deleteAccount:
            return Alert(title: Text("Delete your account?"),
                         message: Text("This deletes your Keel account, the copy in it, and everything on this phone. You'll start again from the beginning."),
                         primaryButton: .destructive(Text("Delete account")) { leave { try await env.sync.deleteAccount(erase: env.eraseAllData) } },
                         secondaryButton: .cancel())
        }
    }

    private func leave(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
                message = nil
            } catch {
                message = "Keel couldn't reach the server, so nothing was deleted. Try again when you're connected."
            }
        }
    }

    // MARK: Pieces

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(KeelFont.eyebrow).tracking(1).foregroundStyle(theme.muted).padding(.leading, 4)
            VStack(spacing: 0) { content() }
                .background(theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.border, lineWidth: 1))
        }
    }

    private func actionRow(_ title: String, _ subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(KeelFont.body).foregroundStyle(theme.attention)
                    Text(subtitle).font(KeelFont.caption).foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(theme.muted)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
