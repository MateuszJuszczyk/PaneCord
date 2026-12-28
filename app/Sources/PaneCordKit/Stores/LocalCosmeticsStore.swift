import Foundation
import ImageIO
import Observation

/// One picture in `local-cosmetics.json`: a file in `LocalCosmetics/`, or a Discord link. The file
/// wins while it exists. Everything else is optional, so a bare `file` or `url` is enough.
public struct LocalCosmeticImage: Codable, Hashable, Sendable {
    public var file: String?
    public var url: String?
    public var animated: Bool?
    public var asset: String?
    public var sku: UInt64?
    // Nameplates only.
    public var label: String?
    public var palette: String?
    public var animatedFile: String?
    public var animatedUrl: String?
}

/// A profile effect: its own full-card layers, or the SKU of one in Discord's catalog.
public struct LocalCosmeticEffect: Codable, Hashable, Sendable {
    public struct Layer: Codable, Hashable, Sendable {
        public var file: String?
        public var url: String?
        public var z: Int?
    }

    public var sku: UInt64?
    public var layers: [Layer]?
}

/// The cosmetics drawn for one user instead of the ones Discord reports.
public struct LocalCosmeticOverride: Codable, Hashable, Sendable {
    public var banner: LocalCosmeticImage?
    public var avatarDecoration: LocalCosmeticImage?
    public var nameplate: LocalCosmeticImage?
    public var profileEffect: LocalCosmeticEffect?

    var isEmpty: Bool { self == LocalCosmeticOverride() }

    /// The names in `LocalCosmetics/` this override points to.
    var files: [String] {
        [banner, avatarDecoration, nameplate].flatMap { [$0?.file, $0?.animatedFile] }.compactMap(\.self)
            + (profileEffect?.layers ?? []).compactMap(\.file)
    }
}

/// Cosmetics the person picked for any user, drawn on this Mac only. Nothing here reaches Discord:
/// the views ask this store before they draw what the account projection reports.
@MainActor @Observable
public final class LocalCosmeticsStore {
    public static let shared = LocalCosmeticsStore()

    public enum Slot: String, CaseIterable, Sendable {
        case banner, avatarDecoration, nameplate, profileEffect
    }

    public enum Failure: Error, Equatable {
        case unsupported, tooLarge, unreadable

        public var message: String {
            switch self {
            case .unsupported: LocalizedString.string("localCosmetics.error.type")
            case .tooLarge: LocalizedString.string("localCosmetics.error.size")
            case .unreadable: LocalizedString.string("localCosmetics.error.unreadable")
            }
        }
    }

    struct Banner: Hashable {
        var url: URL
        var isAnimated: Bool
    }

    enum Effect: Hashable {
        case artwork(ProfileEffect)
        case catalog(Snowflake)

        /// Local layers need no request; `load` reads a SKU from the catalog.
        @MainActor func load(_ load: ((Snowflake) async -> ProfileEffect?)?) async -> ProfileEffect? {
            switch self {
            case .artwork(let effect): effect
            case .catalog(let sku): await load?(sku)
            }
        }
    }

    /// An override with its sources checked once, so drawing an avatar is a dictionary lookup.
    struct Look {
        var banner: Banner?
        var decoration: AvatarDecoration?
        var nameplate: Nameplate?
        var effect: Effect?
    }

    private struct Document: Codable {
        var version: Int?
        var users: [String: LocalCosmeticOverride]
    }

    nonisolated static let sizeLimit = 20 << 20
    nonisolated static let fileTypes = ["png", "apng", "jpg", "jpeg", "gif", "webp"]
    nonisolated static let defaultDirectory = URL.applicationSupportDirectory.appending(path: "PaneCord")

    public private(set) var overrides: [Snowflake: LocalCosmeticOverride] = [:]
    /// Why the file could not be read or written; nil while it is fine or missing.
    public private(set) var lastError: String?
    /// Grows with every change, so a view can reload what it derived from an override.
    public private(set) var revision = 0
    private var resolved: [Snowflake: Look] = [:]
    /// Entries whose key is not a user ID. They draw nothing, but a save writes them back.
    @ObservationIgnored private var unrecognized: [String: LocalCosmeticOverride] = [:]
    @ObservationIgnored private var unsavedImports: Set<String> = []
    @ObservationIgnored private let directory: URL

    private var file: URL { directory.appending(path: "local-cosmetics.json") }
    private var assets: URL { Self.assetDirectory(in: directory) }

    /// `directory` holds `local-cosmetics.json` and the `LocalCosmetics` folder.
    init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory
        reload()
    }

    // MARK: Lookup

    func banner(for userID: Snowflake) -> Banner? { resolved[userID]?.banner }
    func avatarDecoration(for userID: Snowflake) -> AvatarDecoration? { resolved[userID]?.decoration }
    func nameplate(for userID: Snowflake) -> Nameplate? { resolved[userID]?.nameplate }

    /// The effect to draw for a user: local layers need no request, a local SKU replaces the
    /// `equipped` one, and `load` reads either from the catalog.
    func profileEffect(for userID: Snowflake, equipped: Snowflake?,
                       load: ((Snowflake) async -> ProfileEffect?)?) async -> ProfileEffect? {
        await (resolved[userID]?.effect ?? equipped.map(Effect.catalog))?.load(load)
    }

    /// The slots that draw something. A slot whose file is gone or whose link is refused is absent.
    func activeSlots(for userID: Snowflake) -> [Slot] {
        guard let entry = resolved[userID] else { return [] }
        return Slot.allCases.filter {
            switch $0 {
            case .banner: entry.banner != nil
            case .avatarDecoration: entry.decoration != nil
            case .nameplate: entry.nameplate != nil
            case .profileEffect: entry.effect != nil
            }
        }
    }

    // MARK: Changes

    /// Saves `override`, or removes the user when it is empty. Returns whether it was saved.
    @discardableResult
    public func set(_ override: LocalCosmeticOverride, for userID: Snowflake) -> Bool {
        update { $0[userID] = override.isEmpty ? nil : override }
    }

    @discardableResult
    public func remove(for userID: Snowflake) -> Bool { update { $0[userID] = nil } }

    /// Reads the file again. A broken file keeps the overrides already loaded.
    @discardableResult
    public func reload() -> Bool {
        do {
            let data = try Data(contentsOf: file)
            let document = try JSONDecoder().decode(Document.self, from: data)
            try Self.refuseUnknownKeys(in: JSONSerialization.jsonObject(with: data),
                                       known: JSONSerialization.jsonObject(with: JSONEncoder().encode(document)))
            let users = document.users
            var loaded: [Snowflake: LocalCosmeticOverride] = [:]
            unrecognized = [:]
            for (key, value) in users {
                if let id = Snowflake(key), id != 0, String(id) == key { loaded[id] = value } else { unrecognized[key] = value }
            }
            apply(loaded)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            unrecognized = [:]
            apply([:])
        } catch {
            lastError = [LocalizedString.string("localCosmetics.error.json"), Self.place(of: error)]
                .compactMap(\.self).joined(separator: " ")
            return false
        }
        lastError = nil
        return true
    }

    /// Refuses a misspelled key, which would otherwise do nothing and vanish on the next save.
    /// `known` is the same document after decoding, so it holds only the keys that mean something.
    private static func refuseUnknownKeys(in raw: Any, known: Any, path: [String] = []) throws {
        if let raw = raw as? [String: Any], let known = known as? [String: Any] {
            for (key, value) in raw.sorted(by: { $0.key < $1.key }) where !(value is NSNull) {
                guard let match = known[key] else { throw UnknownKey(path: path + [key]) }
                try refuseUnknownKeys(in: value, known: match, path: path + [key])
            }
        } else if let raw = raw as? [Any], let known = known as? [Any] {
            for (index, pair) in zip(raw, known).enumerated() {
                try refuseUnknownKeys(in: pair.0, known: pair.1, path: path + [String(index)])
            }
        }
    }

    private struct UnknownKey: Error { var path: [String] }

    /// Where in the file the problem is, such as `(users.123.baner)`, when the decoder knows.
    private static func place(of error: any Error) -> String? {
        var path = (error as? UnknownKey)?.path ?? []
        switch error as? DecodingError {
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            path = context.codingPath.map(\.stringValue)
        case .keyNotFound(let key, let context):
            path = context.codingPath.map(\.stringValue) + [key.stringValue]
        default: break
        }
        return path.isEmpty ? nil : "(\(path.joined(separator: ".")))"
    }

    private func update(_ change: (inout [Snowflake: LocalCosmeticOverride]) -> Void) -> Bool {
        // The file may have been edited by hand since, and a broken one must not be overwritten.
        guard reload() else { return false }
        let before = filesInUse
        var next = overrides
        change(&next)
        guard write(next) else { return false }
        apply(next)
        deleteImports(before)
        return true
    }

    private func apply(_ next: [Snowflake: LocalCosmeticOverride]) {
        overrides = next
        resolved = next.mapValues(look)
        revision += 1
    }

    private func write(_ overrides: [Snowflake: LocalCosmeticOverride]) -> Bool {
        var users = unrecognized
        for (id, value) in overrides { users[String(id)] = value }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try PrivateCacheFile.write(encoder.encode(Document(version: 1, users: users)), to: file)
            return true
        } catch {
            lastError = LocalizedString.string("localCosmetics.error.save")
            return false
        }
    }

    /// The JSON file for editing by hand, created with its image folder when there is none yet.
    func fileForEditing() -> URL? {
        guard (try? PrivateCacheFile.ensureDirectory(assets)) != nil,
              FileManager.default.fileExists(atPath: file.path) || write(overrides) else { return nil }
        return file
    }

    // MARK: Images

    /// Copies an image into `LocalCosmetics/` and returns its name there.
    func importImage(from source: URL, slot: Slot) throws -> (file: String, isAnimated: Bool) {
        let type = source.pathExtension.lowercased()
        guard Self.fileTypes.contains(type) else { throw Failure.unsupported }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let original = source.resolvingSymlinksInPath()
        guard let size = try? original.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Failure.unreadable }
        guard size <= Self.sizeLimit else { throw Failure.tooLarge }
        guard let data = try? Data(contentsOf: original),
              let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceCopyPropertiesAtIndex(image, 0, nil) != nil else { throw Failure.unreadable }
        let name = "\(slot.rawValue)-\(UUID().uuidString).\(type)"
        do {
            try PrivateCacheFile.ensureDirectory(assets)
            try PrivateCacheFile.write(data, to: assets.appending(path: name))
        } catch {
            throw Failure.unreadable
        }
        unsavedImports.insert(name)
        return (name, CGImageSourceGetCount(image) > 1)
    }

    /// Drops images imported in an editor that was closed without saving them.
    func discardUnsavedImports() {
        deleteImports(unsavedImports)
        unsavedImports = []
    }

    private var filesInUse: Set<String> {
        Set((Array(overrides.values) + Array(unrecognized.values)).flatMap(\.files))
    }

    /// Deletes those of `names` that are copies no override uses any more. The folder is never swept:
    /// a JSON file that is missing for a moment must not cost the images it points to, and files the
    /// person put there are theirs.
    private func deleteImports(_ names: Set<String>) {
        for name in names.subtracting(filesInUse) where Self.isAssetName(name) && Self.isImport(name) {
            try? FileManager.default.removeItem(at: assets.appending(path: name))
        }
    }

    /// Whether `importImage` made this name: `<slot>-<uuid>.<type>`.
    private static func isImport(_ name: String) -> Bool {
        let parts = name.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, Slot(rawValue: String(parts[0])) != nil else { return false }
        return UUID(uuidString: (String(parts[1]) as NSString).deletingPathExtension) != nil
    }

    // MARK: Sources

    /// What an override draws, saved or not.
    func look(_ override: LocalCosmeticOverride) -> Look {
        var result = Look()
        if let image = override.banner, let url = source(file: image.file, url: image.url) {
            result.banner = Banner(url: url, isAnimated: image.animated ?? Self.looksAnimated(url))
        }
        if let image = override.avatarDecoration, let url = source(file: image.file, url: image.url) {
            result.decoration = AvatarDecoration(
                asset: image.asset ?? "local", sku: image.sku ?? 0, url: Self.withoutPassthrough(url),
                isAnimated: image.animated ?? Self.looksAnimated(url))
        }
        if let image = override.nameplate, let url = source(file: image.file, url: image.url) {
            // One animated picture serves as both the still and the hover artwork.
            let moving = image.animated ?? Self.looksAnimated(url) ? url : nil
            result.nameplate = Nameplate(
                asset: image.asset ?? "local", sku: image.sku ?? 0, label: image.label ?? "",
                palette: image.palette.flatMap(NameplatePalette.init(rawValue:)) ?? NameplatePalette.none,
                url: url, animatedURL: source(file: image.animatedFile, url: image.animatedUrl) ?? moving)
        }
        if let effect = override.profileEffect {
            let layers = (effect.layers ?? []).compactMap { layer in
                source(file: layer.file, url: layer.url).map { ProfileEffectLayer(url: $0, z: layer.z ?? 0) }
            }
            if !layers.isEmpty {
                result.effect = .artwork(ProfileEffect(sku: effect.sku ?? 0, layers: layers.sorted { $0.z < $1.z }))
            } else if let sku = effect.sku, sku != 0 {
                result.effect = .catalog(sku)
            }
        }
        return result
    }

    /// The address to draw from, or nil when neither source is usable.
    func source(file: String?, url: String?) -> URL? {
        file.flatMap(localURL) ?? url.flatMap(Self.remoteURL)
    }

    /// The address of a file in `LocalCosmetics/`. Its modification date is part of the address, so
    /// a file replaced under the same name is not drawn from the memory cache.
    private func localURL(_ name: String) -> URL? {
        guard let file = Self.assetFile(name, in: assets) else { return nil }
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let version = Int((modified?.timeIntervalSince1970 ?? 0) * 1000)
        return URL(string: "\(MediaPipeline.localCosmeticScheme)://\(name)?v=\(version)")
    }

    /// A Discord image link, or mock artwork in mock mode. Other hosts would see who looks.
    nonisolated static func remoteURL(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme != MediaPipeline.localCosmeticScheme, MediaPipeline.allowed(url),
              url.host?.lowercased() != "i.scdn.co" else { return nil }
        return url
    }

    /// A guess for links and hand-placed files that do not say. A wrong yes only costs a frame count.
    nonisolated static func looksAnimated(_ url: URL) -> Bool {
        let local = url.scheme == MediaPipeline.localCosmeticScheme
        let name = local ? url.host ?? "" : url.lastPathComponent
        return name.hasPrefix("a_") || ["gif", "apng"].contains((name as NSString).pathExtension.lowercased())
            || (local && name.lowercased().hasSuffix(".webp"))
    }

    /// Links copied from Discord often carry `passthrough=false`, but the artwork view sets it.
    private static func withoutPassthrough(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, items.contains(where: { $0.name == "passthrough" }) else { return url }
        let kept = items.filter { $0.name != "passthrough" }
        parts.queryItems = kept.isEmpty ? nil : kept
        return parts.url ?? url
    }

    // MARK: Files for the media pipeline

    nonisolated static func assetDirectory(in directory: URL) -> URL { directory.appending(path: "LocalCosmetics") }

    /// The file a `panecord-local-cosmetic://<name>` address names, or nil for anything that is not
    /// a plain image name.
    nonisolated static func assetName(_ url: URL) -> String? {
        guard url.scheme == MediaPipeline.localCosmeticScheme, url.path.isEmpty, url.user == nil, url.port == nil,
              let name = url.host, isAssetName(name) else { return nil }
        return name
    }

    /// ASCII letters, digits, `.`, `-` and `_` only, so a name is one path component and one URL host.
    nonisolated private static func isAssetName(_ name: String) -> Bool {
        name.utf8.count <= 255 && !name.hasPrefix(".") && !name.contains("..")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }
            && fileTypes.contains((name as NSString).pathExtension.lowercased())
    }

    /// A regular file directly inside `assets`; a link that leads out of the folder is refused.
    nonisolated private static func assetFile(_ name: String, in assets: URL) -> URL? {
        guard isAssetName(name) else { return nil }
        let file = assets.appending(path: name).standardizedFileURL
        guard file.deletingLastPathComponent().path == assets.standardizedFileURL.path,
              (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return file
    }

    nonisolated static func assetData(for url: URL, in assets: URL) -> Data? {
        guard let name = assetName(url), let file = assetFile(name, in: assets),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= sizeLimit else { return nil }
        return try? Data(contentsOf: file)
    }
}
