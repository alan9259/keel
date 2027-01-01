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
    @State private var leaving = false
    @State private var message: String?
    @State private var confirmSent: String?
    @State private var asking: Question?

    /// Stop syncing found her session gone and couldn't delete the account: offer to stop on this
    /// phone instead, on the screen rather than in a second alert, which could be lost while the
    /// first one closes (fifth review).
    @State private var offerStopHere = false

    private enum Question: Identifiable {
        case stopSyncing, signOut(warning: String?), deleteAccount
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
        // The offer to stop on this phone is for the Stop syncing that just found her session gone;
        // once her session is back (or she's left), it goes (sixth review).
        .onChange(of: env.sync.needsSignIn) { _, lost in if !lost { offerStopHere = false } }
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
                message = nil
                env.sync.chooseToSync()
            }
            .padding(.top, Spacing.xs)
            if let message {
                Text(message).font(KeelFont.caption).foregroundStyle(theme.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
        } catch {
            message = accountMessage(error, signingIn: form == .signIn)
        }
    }

    private func accountMessage(_ error: Error, signingIn: Bool) -> String {
        switch error {
        case SyncError.offline: "Keel couldn't reach the server. Check your connection, or try again in a moment."
        case SyncError.weakPassword: "Choose a stronger password, then try again."
        default: signingIn
            ? "That email and password don't match an account, or the address isn't confirmed yet."
            : "Keel couldn't make your account just now. Try again in a moment."
        }
    }

    /// Her session was lost: she signs in again, to the account this phone backs up to.
    private func signInAgain() async {
        guard let account = env.account() else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            let id = try await account.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password)
            password = ""
            do {
                try env.sync.sessionRenewed(account: id)
                env.requestSync()
            } catch {
                await account.signOut()
                message = "That's a different account. Sign in with the one you back up to."
            }
        } catch {
            message = accountMessage(error, signingIn: true)
        }
    }

    // MARK: Signed in

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text(statusTitle).font(KeelFont.serif(22)).foregroundStyle(theme.text)
                    .accessibilityAddTraits(.isHeader)
                Text(statusDetail).font(KeelFont.body).foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if env.sync.deletionPending {
                // Passes wait; Stop syncing or Delete account below asks again, or she keeps it.
                KeelSecondaryButton("Keep my account") { keepAccount() }
                    .disabled(leaving || env.sync.isLeaving)
            } else if env.sync.needsSignIn {
                VStack(alignment: .leading, spacing: 16) {
                    KeelTextField(label: "Email", placeholder: "you@example.com", text: $email,
                                  keyboard: .emailAddress, textContentType: .emailAddress)
                    KeelTextField(label: "Password", text: $password, isSecure: true, textContentType: .password)
                    KeelPrimaryButton("Sign in", isEnabled: !working && email.contains("@") && !password.isEmpty) {
                        Task { await signInAgain() }
                    }
                }
            } else {
                KeelSecondaryButton("Back up now") { env.requestSync() }
            }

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
                            .accessibilityLabel("Back up Apple Health data")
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
            if Self.showsStillWorking(engineLeaving: env.sync.isLeaving, ownLeaving: leaving) {
                Text("Keel is still working on that.").font(KeelFont.caption).foregroundStyle(theme.muted)
            }

            if offerStopHere && env.sync.needsSignIn && !env.sync.deletionPending {
                stopHereCard
            }

            group("Your account") {
                actionRow("Stop syncing", "Delete your account and its copy. Everything stays on this phone.") {
                    asking = .stopSyncing
                }
                Divider().background(theme.border)
                actionRow("Sign out", "Remove your entries from this phone. They stay in your account.") {
                    asking = .signOut(warning: signOutWarning)
                }
                Divider().background(theme.border)
                actionRow("Delete account", "Delete your account, its copy and everything on this phone.") {
                    asking = .deleteAccount
                }
            }
            .disabled(leaving || env.sync.isLeaving)
            .opacity(leaving || env.sync.isLeaving ? 0.5 : 1)
        }
    }

    /// "Keel is still working on that.": only for an action started before she left the screen and
    /// came back, never for the one she has just started here (Android the same).
    nonisolated static func showsStillWorking(engineLeaving: Bool, ownLeaving: Bool) -> Bool {
        engineLeaving && !ownLeaving
    }

    /// Stop syncing on this phone: her session is gone, so it can't delete the account.
    private var stopHereCard: some View {
        StandardCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Stop syncing on this phone?").font(KeelFont.serif(18)).foregroundStyle(theme.text)
                    .accessibilityAddTraits(.isHeader)
                Text("Keel can't reach your account, so it can't delete it. Everything stays on this phone, and it stops syncing. If your account still exists, its copy stays there until you sign in and delete it."
                     + (env.sync.healthDeletionQueued ? " That includes the copy of your Apple Health data you asked to delete." : ""))
                    .font(KeelFont.body).foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                KeelPrimaryButton("Stop syncing", isEnabled: !leaving) {
                    leave {
                        try env.sync.leaveWithoutAccount()
                        await env.account()?.signOut()
                    }
                }
                KeelSecondaryButton("Not now") { offerStopHere = false }
            }
        }
    }

    /// What signing out would cost, when it's more than her entries leaving this phone.
    private var signOutWarning: String? {
        if env.sync.deletionPending {
            return "Your account may already be deleted. If you sign out now, the entries on this phone are deleted too, and there may be no other copy."
        }
        if env.sync.unsentCount > 0 {
            return "Some changes haven't backed up yet. If you sign out now, they'll be lost."
        }
        if env.sync.needsSignIn {
            return "Keel can't check your account until you sign in again. If you sign out now, the entries on this phone are deleted."
        }
        return nil
    }

    private var statusTitle: String {
        if env.sync.deletionPending { return "Deleting your account" }
        if env.sync.needsSignIn { return "Sign in again" }
        switch env.sync.mode {
        case .syncing: return "Backed up"
        case .paused: return "Backup is paused"
        default: return "Backing up your entries"
        }
    }

    private var statusDetail: String {
        if env.sync.deletionPending { return "Keel hasn't heard yet whether your account was deleted. Try again below, or keep your account." }
        if env.sync.needsSignIn { return "Keel can't reach your account until you sign in again. Your entries are safe on this phone." }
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
                         primaryButton: .destructive(Text("Stop syncing")) { leave(stopping: true) { try await env.sync.stopSyncing() } },
                         secondaryButton: .cancel())
        case .signOut(let warning):
            let text = warning
                ?? "Your entries leave this phone. They're safe in your account, and come back when you sign in again."
            return Alert(title: Text("Sign out?"), message: Text(text),
                         primaryButton: .destructive(Text(warning != nil ? "Sign out anyway" : "Sign out")) {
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

    private func leave(stopping: Bool = false, _ work: @escaping () async throws -> Void) {
        guard !leaving else { return }
        leaving = true
        offerStopHere = false
        message = nil
        Task {
            defer { leaving = false }
            do {
                try await work()
                message = nil
            } catch SyncError.offline {
                message = "Keel couldn't reach the server, so it doesn't know yet whether your account was deleted. Try again when you're connected."
            } catch SyncError.signedOut where stopping {
                message = nil
                offerStopHere = true   // it couldn't delete the account: offer to stop here
            } catch SyncError.notSettled {
                message = "Keel hasn't heard yet whether your account was deleted. Try again in a few minutes."
            } catch SyncError.alreadyLeaving {
                message = nil   // one is under way (she came back to the screen): the line above says so
            } catch SyncError.signedOut {
                message = "Keel can't reach your account. Sign in again to delete it, or stop syncing to keep everything on this phone."
            } catch {
                message = "Nothing was deleted. Try again in a moment."
            }
        }
    }

    /// "Keep my account": the server says whether the deletion happened.
    private func keepAccount() {
        guard !leaving else { return }
        leaving = true
        message = nil
        Task {
            defer { leaving = false }
            do {
                if try await env.sync.keepAccount() {
                    message = "Your account had already been deleted. Everything stays on this phone."
                } else {
                    message = env.sync.needsSignIn
                        ? "Your account is kept. Sign in again to carry on backing up."
                        : "Your account is kept, and backing up starts again."
                    env.requestSync()
                }
            } catch SyncError.notSettled {
                message = "Keel hasn't heard yet whether your account was deleted. Try again in a few minutes."
            } catch SyncError.alreadyLeaving, SyncError.nothingPending {
                message = nil   // under way, or settled meanwhile: the screen shows where things are
            } catch {
                message = "Keel hasn't heard back from the server yet. Try again in a moment."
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
