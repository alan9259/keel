import SwiftUI
import SwiftData
import UIKit

struct SettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.keelTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var showCloseDialog = false
    @State private var typed = ""
    /// Shown when she turns push on but notifications are off for Keel in iOS
    /// Settings (iOS won't re-prompt, so we point her there).
    @State private var showBlockedAlert = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ScreenHeader(title: "Settings", titleSize: 28) { dismiss() }

                group("Notifications") {
                    toggleRow("bell.fill", "Push notifications", "Reminders and alerts",
                              Binding(get: { env.settings.pushNotifications }, set: { setPushEnabled($0) }))
                    Divider().background(theme.border)
                    toggleRow("iphone.radiowaves.left.and.right", "Haptic feedback", "Vibration on interactions",
                              Binding(get: { env.settings.haptics }, set: { env.settings.haptics = $0 }))
                    Divider().background(theme.border)
                    // Reminders show on the lock screen, so names are hers to turn on.
                    toggleRow("pills", "Medicine names in reminders", "Shown on your lock screen when on",
                              Binding(get: { env.settings.medicineNamesInReminders },
                                      set: { env.settings.medicineNamesInReminders = $0
                                             Haptics.selection()
                                             env.refreshMedicationReminders() }))
                }

                // Optional check-in items she can choose to note. Alcohol is on by default.
                VStack(alignment: .leading, spacing: 8) {
                    group("Check-in") {
                        toggleRow("wineglass", "Alcohol", "Add a count to your check-in",
                                  Binding(get: { env.settings.notesAlcohol },
                                          set: { env.settings.notesAlcohol = $0; Haptics.selection() }))
                    }
                    Text("Some women find it useful to have this alongside everything else. It's here if you want it, and off if you don't.")
                        .font(KeelFont.caption).foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }

                // Back up and sync (P3c): only in builds with a backend (debug until P5).
                if env.offersBackupAndSync {
                    group("Backup") {
                        NavigationLink(value: MainRoute.backupSync) { linkRow("icloud.and.arrow.up", "Back up and sync") }
                            .buttonStyle(.plain)
                    }
                }

                // The privacy summary, with the full policy and Support linked from it.
                group("Privacy") {
                    NavigationLink(value: MainRoute.privacy) { linkRow("hand.raised.fill", PrivacySummary.title) }
                        .buttonStyle(.plain)
                }

                // Only in local-only mode: while she syncs, Settings offers Delete account,
                // Stop syncing and Sign out instead (D12, S21; those screens come with P3c).
                if env.sync.mode.dataOptions.contains(.deleteAllMyData) {
                    accountGroup
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .background(theme.background.ignoresSafeArea())
        .keelFeatureScreen()
        .overlay { if showCloseDialog { closeDialog } }
        .alert("Turn on notifications", isPresented: $showBlockedAlert) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Notifications are turned off for Keel. To get reminders and alerts, turn them on in Settings.")
        }
    }

    /// Master push switch. Only turns on once notifications can actually be
    /// delivered, so it never sits "on" while nothing can fire. If they're blocked
    /// in iOS Settings, iOS won't re-prompt, so point her to Settings instead of
    /// silently doing nothing.
    private func setPushEnabled(_ on: Bool) {
        guard on else {
            env.setPushNotificationsEnabled(false)
            return
        }
        Task {
            switch NotificationService.gate(for: await env.notifications.authorizationStatus()) {
            case .request:
                if await env.notifications.requestAuthorization() {
                    env.setPushNotificationsEnabled(true)
                } else {
                    showBlockedAlert = true
                }
            case .proceed:
                env.setPushNotificationsEnabled(true)
            case .blocked:
                showBlockedAlert = true
            }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(KeelFont.eyebrow).tracking(1).foregroundStyle(theme.muted).padding(.leading, 4)
            VStack(spacing: 0) { content() }
                .background(theme.card)
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.border, lineWidth: 1))
        }
    }

    private func toggleRow(_ symbol: String, _ title: String, _ subtitle: String, _ isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(theme.accent).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(KeelFont.body).foregroundStyle(theme.text)
                Text(subtitle).font(KeelFont.caption).foregroundStyle(theme.muted)
            }
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().tint(theme.accent)
        }.padding(14)
    }

    private func linkRow(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(theme.accent).frame(width: 24)
            Text(title).font(KeelFont.body).foregroundStyle(theme.text)
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(theme.muted)
        }
        .padding(14)
        // The whole row is the tap target, not just the text and chevron (a plain-style
        // button or link otherwise ignores taps on the Spacer's empty gap).
        .contentShape(Rectangle())
    }

    private var accountGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("YOUR DATA").font(KeelFont.eyebrow).tracking(1).foregroundStyle(theme.muted).padding(.leading, 4)
            Button { showCloseDialog = true; typed = "" } label: {
                HStack(spacing: 14) {
                    Image(systemName: "person.crop.circle.badge.xmark").font(.system(size: 17))
                        .foregroundStyle(theme.attention).frame(width: 40, height: 40)
                        .background(theme.attention.opacity(0.1)).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Delete all my data").font(KeelFont.body).foregroundStyle(theme.attention)
                        Text("Everything Keel has stored on this phone").font(KeelFont.caption).foregroundStyle(theme.muted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(theme.muted)
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(theme.card)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.attention.opacity(0.18), lineWidth: 1))
        }
    }

    private var closeDialog: some View {
        ZStack(alignment: .bottom) {
            theme.scrim.ignoresSafeArea().onTapGesture { showCloseDialog = false }
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 20)).foregroundStyle(theme.attention)
                        .frame(width: 44, height: 44)
                        .background(theme.attention.opacity(0.1)).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Delete all your data?").font(KeelFont.serif(18, weight: .semibold)).foregroundStyle(theme.text)
                        Text("This permanently deletes everything Keel has stored on this phone: your entries, medicines, reminders, settings and app lock. It can't be undone. Backup files you've exported aren't affected.")
                            .font(KeelFont.caption).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(Text("Type "))\(Text("DELETE").font(.system(.footnote, design: .monospaced).weight(.semibold)))\(Text(" to confirm"))")
                        .font(KeelFont.caption).foregroundStyle(theme.muted)
                    TextField("DELETE", text: $typed)
                        .font(.system(.body, design: .monospaced)).foregroundStyle(theme.text)
                        .autocorrectionDisabled().textInputAutocapitalization(.characters)
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .background(theme.inputBackground).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                HStack(spacing: 12) {
                    Button { showCloseDialog = false } label: {
                        Text("Cancel").font(KeelFont.body).foregroundStyle(theme.text)
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.border, lineWidth: 1))
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }.buttonStyle(.plain)
                    Button(action: closeAccount) {
                        Text("Delete").font(KeelFont.body).foregroundStyle(theme.onFill)
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(theme.attention).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(typed != "DELETE").opacity(typed == "DELETE" ? 1 : 0.5)
                }
            }
            .padding(22)
            .background(theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(16)
        }
    }

    private func closeAccount() {
        guard typed == "DELETE" else { return }
        env.eraseAllData()
    }
}
