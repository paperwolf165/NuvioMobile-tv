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
        VStack(alignment: .leading, spacing: SettingsDesignMetrics.sectionSpacing) {
            if showsAccount {
                SettingsSectionCard(title: "Account", subtitle: "Sync addons, profiles, and progress across Nuvio devices") {
                    accountRows
                }
            }
            if showsProfiles {
                SettingsSectionCard(title: "Profiles", subtitle: "Switching profiles asks for the PIN on locked profiles") {
                    profileRows
                }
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
    private var accountRows: some View {
        if let email = auth.signedInEmail {
            SettingsPlainRow(
                icon: "person.crop.circle.fill",
                title: email.tvSafe,
                subtitle: addons.syncMessage ?? "Signed in"
            )
            SettingsPlainRow(
                icon: "rectangle.portrait.and.arrow.right",
                title: "Sign Out",
                subtitle: "Remove your account from this Apple TV",
                destructive: true,
                action: onSignOut
            )
            .focused(focus, equals: .logout)
        } else {
            SettingsPlainRow(
                icon: "person.crop.circle",
                title: "Guest Mode",
                subtitle: "Library and addons stay on this Apple TV."
            )
            SettingsPlainRow(
                icon: "person.crop.circle.badge.checkmark",
                title: "Sign In",
                subtitle: "Scan a code with your phone or use your email",
                showsChevron: true,
                action: auth.showSignIn
            )
            .focused(focus, equals: .account)
        }
    }

    @ViewBuilder
    private var profileRows: some View {
        if profiles.profiles.isEmpty {
            SettingsPlainRow(icon: "person.circle", title: "Primary Profile", subtitle: "Sign in to add profiles")
        } else {
            // One row per profile; switching goes through the profile
            // gateway so PIN-locked profiles still ask for their PIN.
            ForEach(profiles.profiles) { profile in
                let isActive = profile.profileIndex == profiles.activeProfileID
                let details = [
                    isActive ? "Watching now" : nil,
                    profiles.isPinEnabled(profile.profileIndex) ? "PIN protected" : nil,
                    profile.profileIndex == 1 ? "Primary" : nil,
                ].compactMap { $0 }
                SettingsPlainRow(
                    icon: isActive ? "checkmark.circle.fill" : "person.circle",
                    title: profile.name.tvSafe,
                    subtitle: details.isEmpty ? nil : details.joined(separator: " · "),
                    value: "Edit",
                    showsChevron: true,
                    action: { editingProfile = profile }
                )
                .focused(focus, equals: .profile(profile.profileIndex))
            }
            if profiles.profiles.count > 1 {
                SettingsPlainRow(
                    icon: "person.2.circle",
                    title: "Switch Profile",
                    subtitle: "Open Who's watching",
                    showsChevron: true,
                    action: { NotificationCenter.default.post(name: .nuvioShowProfileGateway, object: nil) }
                )
            }
            if auth.session != nil, profiles.profiles.count < TVProfile.maxProfiles {
                SettingsPlainRow(
                    icon: "plus.circle",
                    title: "Add Profile",
                    subtitle: "Up to \(TVProfile.maxProfiles) profiles",
                    showsChevron: true,
                    action: { showsAddProfile = true }
                )
            }
        }
    }
}
