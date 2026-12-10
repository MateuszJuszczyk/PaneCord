import CryptoKit
import Foundation

enum CommunityThemeCatalog {
    private static let origin = "https://raw.githubusercontent.com/ViceVerse-cz/Serein"
    private static let catalogURL = URL(string: origin + "/main/extensions/catalog.json")!
    private static let apiVersion = 1
    /// File extension of a theme package in the catalog.
    static let packageExtension = "serein-extension"
    private static let catalogLimit = 128 * 1024
    // The gallery is for palette packages. Upstream's wallpaper bundles are several MiB.
    private static let packageLimit = 256 * 1024

    struct Entry: Decodable, Equatable, Identifiable, Sendable {
        let manifest: Manifest
        let releaseURL: URL
        let sha256: String
        let downloadBytes: Int
        let sourceCommit: String

        var id: String { manifest.id }

        enum CodingKeys: String, CodingKey {
            case manifest, sha256
            case releaseURL = "release_url"
            case downloadBytes = "download_bytes"
            case sourceCommit = "source_commit"
        }

        fileprivate var supported: Bool {
            guard manifest.apiVersion == CommunityThemeCatalog.apiVersion, manifest.kind == "theme",
                  manifest.id.utf8.count <= 64, isSlug(manifest.id),
                  !manifest.name.isEmpty, manifest.name.utf8.count <= 128,
                  manifest.author.utf8.count <= 128, manifest.license.utf8.count <= 128,
                  manifest.capabilities?.isEmpty != false, manifest.actions?.isEmpty != false,
                  (1...CommunityThemeCatalog.packageLimit).contains(downloadBytes),
                  isLowercaseHex(sha256, length: 64), isLowercaseHex(sourceCommit, length: 40) else { return false }

            let filename = releaseURL.lastPathComponent
            return releaseURL.pathExtension == CommunityThemeCatalog.packageExtension
                && isSlug(String(filename.dropLast(CommunityThemeCatalog.packageExtension.count + 1)))
                && releaseURL.absoluteString == "\(CommunityThemeCatalog.origin)/\(sourceCommit)/extensions/themes/\(filename)"
        }
    }

    struct Manifest: Decodable, Equatable, Sendable {
        let apiVersion: Int
        let id: String
        let name: String
        let version: String
        let author: String
        let license: String
        let source: String
        let kind: String
        let capabilities: [String]?
        let actions: [String]?

        enum CodingKeys: String, CodingKey {
            case apiVersion = "api_version"
            case id, name, version, author, license, source, kind, capabilities, actions
        }
    }

    enum Failure: Error {
        case download, invalidCatalog, invalidPackage
    }

    @concurrent static func browse() async throws -> [Entry] {
        try entries(from: await download(catalogURL, limit: catalogLimit))
    }

    @concurrent static func preview(_ entry: Entry) async throws -> CommunityTheme {
        guard entry.supported else { throw Failure.invalidPackage }
        return try theme(from: await download(entry.releaseURL, limit: entry.downloadBytes), entry: entry)
    }

    static func entries(from data: Data) throws -> [Entry] {
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        guard catalog.api_version == apiVersion else { throw Failure.invalidCatalog }
        var seen = Set<String>()
        return catalog.entries.compactMap(\.theme).filter { $0.supported && seen.insert($0.id).inserted }
    }

    static func theme(from data: Data, entry: Entry) throws -> CommunityTheme {
        guard entry.supported, data.count == entry.downloadBytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == entry.sha256 else {
            throw Failure.invalidPackage
        }
        let package = try JSONDecoder().decode(Package.self, from: data)
        guard package.manifest == entry.manifest, package.wasm?.isEmpty != false else {
            throw Failure.invalidPackage
        }
        let light = package.theme.light?.palette
        let dark = package.theme.dark?.palette
        guard light != nil || dark != nil else { throw Failure.invalidPackage }
        return CommunityTheme(id: entry.id, name: entry.manifest.name, light: light, dark: dark,
                              bodySize: package.theme.style?.body_size, radius: package.theme.style?.widget_radius)
    }

    private static func download(_ url: URL, limit: Int) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        let result = await BoundedMediaDownload.fetch(url, limit: limit, configuration: configuration) { candidate in
            candidate.absoluteString == url.absoluteString
        }
        try Task.checkCancellation()
        guard case .data(let data) = result else { throw Failure.download }
        return data
    }

    private struct Catalog: Decodable {
        let api_version: Int
        let entries: [CatalogRecord]
    }

    private struct CatalogRecord: Decodable {
        let theme: Entry?

        init(from decoder: Decoder) throws {
            let fields = try? decoder.container(keyedBy: Entry.CodingKeys.self)
            let manifest = try? fields?.decode(Header.self, forKey: .manifest)
            theme = manifest?.kind == "theme" ? try? Entry(from: decoder) : nil
        }

        private struct Header: Decodable { let kind: String }
    }

    private struct Package: Decodable {
        let manifest: Manifest
        let theme: Variants
        let wasm: [UInt8]?

        struct Variants: Decodable {
            let light: Variant?
            let dark: Variant?
            let style: Style?
        }

        struct Style: Decodable {
            let body_size: Double?
            let widget_radius: Double?
        }

        struct Variant: Decodable {
            let colors: [String: String]?

            var palette: ThemePalette? {
                guard let colors else { return nil }
                let palette = ThemePalette(colors: colors)
                return [palette.base, palette.sidebar, palette.chat, palette.raised, palette.accent].contains { $0 != nil }
                    ? palette : nil
            }
        }
    }
}

private func isSlug(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
}

private func isLowercaseHex(_ value: String, length: Int) -> Bool {
    value.utf8.count == length && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}
