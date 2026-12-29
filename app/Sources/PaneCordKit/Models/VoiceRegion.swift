import Foundation

/// One voice region. `id` is the token Discord puts in a channel's `rtc_region`; `name` is
/// the label the client shows.
public struct VoiceRegion: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// The region Discord measured as closest to this account.
    public var isOptimal: Bool
    /// Discord still lists the region but no longer assigns new calls to it.
    public var isDeprecated: Bool
    /// A region a guild defined itself rather than one Discord operates.
    public var isCustom: Bool
    public var isPrimary: Bool

    public init(id: String, name: String, isOptimal: Bool = false, isDeprecated: Bool = false,
                isCustom: Bool = false, isPrimary: Bool = false) {
        self.id = id
        self.name = name
        self.isOptimal = isOptimal
        self.isDeprecated = isDeprecated
        self.isCustom = isCustom
        self.isPrimary = isPrimary
    }

    /// The label a picker shows: the name, with the two states worth naming appended.
    public var label: String {
        var parts = [name.isEmpty ? id : name]
        if isOptimal { parts.append(LocalizedString.string("voice.region.closest")) }
        if isDeprecated { parts.append(LocalizedString.string("voice.region.deprecated")) }
        return parts.joined(separator: " · ")
    }

    /// A deprecated region is still selectable, because a channel may already be pinned to
    /// one; only the label says so.
    public var isSelectable: Bool { !id.isEmpty }
}
