import SwiftUI

struct MentionProfileTarget: Identifiable {
    let id: Snowflake
}

/// Message projections carry mention IDs and labels. Fetch the actual account
/// before showing its avatar, handle, notes or badges.
struct MentionProfilePopover: View {
    let id: Snowflake
    let actions: RowActions
    let developerMode: Bool
    @State private var profile: UserProfile?
    @State private var unavailable = false

    var body: some View {
        Group {
            if let profile {
                UserProfileView(user: profile.user, developerMode: developerMode,
                                note: actions.note?(id),
                                saveNote: actions.saveNote.map { save in { await save(id, $0) } },
                                loadBadges: actions.loadBadges.map { load in { await load(id) } },
                                loadProfileEffect: actions.loadProfileEffect,
                                initialProfile: profile)
            } else if unavailable {
                Text(LocalizedString.string("profile.unavailable")).padding()
            } else {
                ProgressView(LocalizedString.string("profile.loading")).padding()
            }
        }
        .task(id: id) {
            profile = nil
            unavailable = false
            let loaded = await actions.loadProfile?(id)
            guard !Task.isCancelled else { return }
            if let loaded, loaded.user.id == id { profile = loaded }
            else { unavailable = true }
        }
    }
}
