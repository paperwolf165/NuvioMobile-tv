import SwiftUI

struct SettingsAccountSection: View {
    @ObservedObject var auth: AuthStore
    @ObservedObject var addons: AddonStore
    @ObservedObject var profiles: TVProfileStore
    var focus: FocusState<SettingsView.Action?>.Binding
    var showsAccount = true
    var showsProfiles = true
    let onSignOut: () -> Void
    @State private var editingProfile: TVProfile?
    @State private var showsAddProfile = false

    var body: some View {
        NuvioPanel {
            VStack(alignment: .leading, spacing: 20) {
                if showsAccount { accountRow }
                if showsAccount && showsProfiles { Divider() }
                if showsProfiles { profileRow }
            }
        }
        .sheet(item: $editingProfile) { profile in
            ProfileEditingSheet(profile: profile, isNew: false)
        }
        .sheet(isPresented: $showsAddProfile) {
            ProfileEditingSheet(
                profile: TVProfile(
                    profileIndex: nextProfileIndex,
                    name: "New Profile"
                ),
                isNew: true
            )
        }
    }

    /// Android `ProfileManager.nextProfileId`: the lowest free id in 2...6.
    private var nextProfileIndex: Int {
        let used = Set(profiles.profiles.map(\.profileIndex))
        return (2...TVProfile.maxProfiles).first { !used.contains($0) }
            ?? TVProfile.maxProfiles + 1
    }

    @ViewBuilder
    private var accountRow: some View {
        if let email = auth.signedInEmail {
            HStack(spacing: 18) {
                Label(email.tvSafe, systemImage: "checkmark.circle.fill")
                    .font(.headline)
                Spacer()
                NuvioButton(
                    title: "Sign Out",
                    symbol: "rectangle.portrait.and.arrow.right",
                    destructive: true,
                    action: onSignOut
                )
                .frame(width: 250)
                .focused(focus, equals: .logout)
            }
            if let message = addons.syncMessage {
                NuvioStatusMessage(message: message, symbol: "arrow.triangle.2.circlepath")
            }
        } else {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Guest Mode").font(.headline)
                    Text("Library and addons stay on this Apple TV.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                NuvioButton(
                    title: "Sign In",
                    symbol: "person.crop.circle.badge.checkmark",
                    prominent: true,
                    action: auth.showSignIn
                )
                .frame(width: 250)
                .focused(focus, equals: .account)
            }
        }
    }

    @ViewBuilder
    private var profileRow: some View {
        if profiles.profiles.isEmpty {
            Label("Primary Profile", systemImage: "person.circle")
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                // One row per profile; switching goes through the profile
                // gateway so PIN-locked profiles still ask for their PIN
                // (selecting here used to switch without it).
                ForEach(profiles.profiles) { profile in
                    let isActive = profile.profileIndex == profiles.activeProfileID
                    HStack(spacing: 16) {
                        Label {
                            Text(profile.name.tvSafe).lineLimit(1)
                        } icon: {
                            Image(systemName: isActive ? "checkmark.circle.fill" : "person.circle")
                        }
                        .font(.headline)
                        if profiles.isPinEnabled(profile.profileIndex) {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(NuvioDesignTokens.Colors.secondaryText)
                                .accessibilityLabel("PIN protected")
                        }
                        if isActive {
                            Text("Active")
                                .nuvioTextStyle(.metadata)
                                .foregroundStyle(NuvioDesignTokens.Colors.secondaryText)
                        }
                        Spacer()
                        NuvioButton(
                            title: "Edit",
                            symbol: "pencil.circle",
                            action: { editingProfile = profile }
                        )
                        .frame(width: 200)
                        .focused(focus, equals: .profile(profile.profileIndex))
                    }
                }
                HStack(spacing: 16) {
                    if profiles.profiles.count > 1 {
                        NuvioButton(
                            title: "Switch Profile",
                            symbol: "person.2.circle",
                            action: { NotificationCenter.default.post(name: .nuvioShowProfileGateway, object: nil) }
                        )
                        .frame(width: 320)
                    }
                    if auth.session != nil, profiles.profiles.count < TVProfile.maxProfiles {
                        NuvioButton(
                            title: "Add Profile",
                            symbol: "plus.circle",
                            action: { showsAddProfile = true }
                        )
                        .frame(width: 280)
                    }
                }
                // Full-width section so moving down from the trailing Edit
                // buttons reaches these leading actions.
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            }
        }
    }
}
