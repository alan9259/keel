import SwiftUI

@main
struct KeelApp: App {
    @State private var launch = AppLaunch()

    var body: some Scene {
        WindowGroup {
            if let env = launch.env {
                ThemedRoot()
                    .environment(env)
                    .modelContainer(env.container)
            } else {
                StoreRecoveryRoot(launch: launch)
            }
        }
    }
}

/// Opens her stores at launch and builds the app around them. If they can't be opened,
/// `env` stays nil and she sees `StoreRecoveryView`; her data is never deleted to get
/// past a failed open (see `KeelSchema.openStores`).
@MainActor
@Observable
final class AppLaunch {
    private(set) var env: AppEnvironment?
    private(set) var failure: StoreOpenFailure?
    /// Set when a retry she asked for failed again, so the screen can say so.
    private(set) var retryFailed = false

    /// `folder` is for tests; nil opens the app's real stores.
    private let folder: URL?

    init(folder: URL? = nil) {
        self.folder = folder
        open()
    }

    /// Try again (her tap, or coming back to the app).
    func retry(userInitiated: Bool) {
        guard env == nil else { return }
        open()
        if userInitiated { retryFailed = env == nil }
    }

    /// "Start fresh": set the old stores aside (never deleted), then open empty ones.
    func startFresh() throws {
        guard env == nil else { return }
        try KeelSchema.setAsideStores(in: folder)
        open()
    }

    private func open() {
        switch KeelSchema.openStores(in: folder) {
        case .opened(let container, _):
            failure = nil
            env = AppEnvironment(container: container, provider: AppEnvironment.makeProvider())
        case .failed(let failure):
            self.failure = failure
        }
    }
}

/// Applies the chosen colour scheme (forced for Light/Dark, or `nil` to follow
/// the device for System), then lets `ThemedContent` — a genuine descendant —
/// read the resolved scheme. This split matters: a view sits *above* the scheme
/// it sets on its own subtree, so if it read `\.colorScheme` itself the value
/// would be stuck at the default and "System" would never go dark.
///
/// `SettingsStore` is `@Observable`, so changing colour mode or theme re-renders
/// this and updates the whole app live.
private struct ThemedRoot: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ThemedContent()
            .preferredColorScheme(env.settings.colourMode.preferredColorScheme)
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    // Re-lock only if she was away past the grace window (checked first,
                    // so the gate is up before anything behind it does work).
                    env.lock.applyForeground()
                    // If she changed time zone while away, her entries stay on their days (P1e),
                    // before auto-log looks for today's doses.
                    env.keepEntriesOnTheirDays()
                    // Fill in today's due doses for auto-log medicines on return.
                    env.autoLogTodaysDoses()
                    // Pull the latest from Apple Health each time she opens the app.
                    env.syncHealthData()
                case .background:
                    // Note when she left; a return after the grace window re-locks.
                    env.lock.markBackgrounded()
                default:
                    break
                }
            }
    }
}

/// Reads the now-resolved colour scheme (system appearance in System mode, or the
/// forced one otherwise) and injects the matching theme around the app.
private struct ThemedContent: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let theme = KeelTheme.resolve(themeID: env.settings.themeID, isDark: scheme == .dark)
        ZStack {
            RootView()
            // Hide content in the app switcher / while inactive when the lock is on,
            // even before the full gate takes over (the snapshot is taken while inactive).
            if env.lock.isEnabled && !env.lock.isLocked && scenePhase != .active {
                theme.background.ignoresSafeArea()
                    .overlay(Image(systemName: env.lock.biometry.symbol)
                        .font(.system(size: 40)).foregroundStyle(theme.accent.opacity(0.5)))
            }
            if env.lock.isLocked {
                LockGate()
            }
        }
        .environment(\.keelTheme, theme)
        .tint(theme.accent)
    }
}
