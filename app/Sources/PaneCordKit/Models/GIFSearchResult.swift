import Foundation

public struct GIFSearchResult: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let url: URL
    public let previewURL: URL?
    public var source: URL?
    public var width: UInt32 = 0
    public var height: UInt32 = 0
}
