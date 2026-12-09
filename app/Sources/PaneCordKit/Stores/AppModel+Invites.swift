import Foundation

extension AppModel {
    /// The invite a message link names, resolved once and shared by every card that shows it.
    /// Nil when the invite is invalid or expired.
    func invitePreviewCached(_ code: String) async -> InvitePreview? {
        let service = self.service
        return await invitePreviews.preview(code: code) { try await service.invitePreview(code: $0) }
    }
}
