import SwiftUI

/// Shown instead of the app when her stores can't be opened at launch. There's no
/// `AppEnvironment` yet, so this applies her colour mode and theme itself, from the same
/// settings `ThemedRoot` uses (split in two for the same reason: a view sits above the
/// colour scheme it sets).
struct StoreRecoveryRoot: View {
    let launch: AppLaunch
    @State private var settings = SettingsStore()

    var body: some View {
        StoreRecoveryThemed(launch: launch, themeID: settings.themeID)
            .preferredColorScheme(settings.colourMode.preferredColorScheme)
    }
}

private struct StoreRecoveryThemed: View {
    let launch: AppLaunch
    let themeID: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = KeelTheme.resolve(themeID: themeID, isDark: scheme == .dark)
        StoreRecoveryView(launch: launch)
            .environment(\.keelTheme, theme)
            .tint(theme.accent)
    }
}

/// "Keel can't open your entries": says plainly that her entries are still on the
/// phone and unchanged, why if we know (storage), and what she can do. It retries by
/// itself whenever she comes back to the app (space freed, phone unlocked).
struct StoreRecoveryView: View {
    let launch: AppLaunch
    @Environment(\.keelTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var confirmStartFresh = false
    @State private var startFreshFailed = false
    @State private var showNoMailApp = false

    private var lowStorage: Bool { launch.failure?.reason == .lowStorage }

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: Spacing.lg) {
                    Image(systemName: lowStorage ? "internaldrive" : "book.closed")
                        .font(.system(size: 40)).foregroundStyle(theme.accent)
                        .accessibilityHidden(true)
                        .padding(.top, Spacing.xxl)
                    Text(Self.title)
                        .font(KeelFont.h2).foregroundStyle(theme.heading)
                        .multilineTextAlignment(.center)
                    ForEach(Self.body(lowStorage: lowStorage), id: \.self) { paragraph in
                        Text(paragraph)
                            .font(KeelFont.bodyLarge).foregroundStyle(theme.text)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if launch.retryFailed {
                        Text(Self.stillNotOpening)
                            .font(KeelFont.body).foregroundStyle(theme.attention)
                            .multilineTextAlignment(.center)
                    }
                    VStack(spacing: Spacing.md) {
                        KeelPrimaryButton("Try again") { launch.retry(userInitiated: true) }
                        KeelSecondaryButton("Email support") { emailSupport() }
                        KeelTextLink("Start fresh") { confirmStartFresh = true }
                    }
                    .padding(.top, Spacing.md)
                }
                .padding(.horizontal, Spacing.screenH).padding(.bottom, Spacing.lg)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
        }
        // Retry when she comes back from another app (she may have freed space), even if
        // a system alert keeps the app inactive rather than active (seen on the
        // simulator: `.active` alone never fired), and when the phone is unlocked, which
        // makes the files readable again after a background launch before first unlock.
        .onChange(of: scenePhase) { old, new in
            if old == .background || new == .active { launch.retry(userInitiated: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            launch.retry(userInitiated: false)
        }
        .confirmationDialog("Start fresh?", isPresented: $confirmStartFresh, titleVisibility: .visible) {
            Button("Start fresh", role: .destructive) {
                do { try launch.startFresh() } catch { startFreshFailed = true }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.startFreshMessage)
        }
        .alert("Keel couldn't start fresh", isPresented: $startFreshFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Nothing was changed. Try again, or email us and we'll help.")
        }
        .alert("No email app set up", isPresented: $showNoMailApp) {
            Button("Copy email address") { UIPasteboard.general.string = FeedbackMail.address }
            Button("OK", role: .cancel) {}
        } message: {
            Text("We couldn't find an email app to open. You can copy our address and write to us from anywhere: \(FeedbackMail.address)")
        }
    }

    static let title = "Keel can't open your entries"

    static func body(lowStorage: Bool) -> [String] {
        if lowStorage {
            return [
                "Your iPhone is almost out of space, and Keel needs a little room to open your entries after an update. They're safe on this iPhone and haven't been changed.",
                "Free up some space in Settings > General > iPhone Storage, then try again.",
            ]
        }
        return [
            "Something is stopping Keel from opening your entries. They're still on this iPhone and haven't been changed.",
            "Try again, and if it keeps happening, email us and we'll help.",
        ]
    }

    static let stillNotOpening = "Still not opening. Your entries are unchanged."

    static let startFreshMessage = "Keel will open empty. Your current entries are moved aside on this iPhone, not deleted, so we can help you get them back."

    /// A support email in her default mail app; if she has none, the address to copy
    /// (same as About and Your privacy).
    private func emailSupport() {
        guard let url = FeedbackMail.url(kind: .support, version: DeviceContext.appVersion,
                                         os: DeviceContext.osVersion, device: DeviceContext.deviceModel) else {
            showNoMailApp = true
            return
        }
        openURL(url) { accepted in
            if !accepted { showNoMailApp = true }
        }
    }
}
