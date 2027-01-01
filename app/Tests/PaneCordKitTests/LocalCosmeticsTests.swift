import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PaneCordKit

/// Cosmetics picked on this Mac: how they are stored, which sources they accept, and that the
/// render points draw them instead of what the account reports. Every store has its own folder.
@MainActor
@Suite final class LocalCosmeticsTests {
    private static let user: Snowflake = 123_456_789_012_345_678

    private struct Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "LocalCosmeticsTests-\(UUID().uuidString)")
        var json: URL { url.appending(path: "local-cosmetics.json") }
        var assets: URL { LocalCosmeticsStore.assetDirectory(in: url) }

        @discardableResult func image(_ path: String, type: UTType = .png, frames: Int = 1) throws -> URL {
            let target = url.appending(path: path)
            let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let destination = try #require(CGImageDestinationCreateWithURL(target as CFURL, type.identifier as CFString, frames, nil))
            for frame in 0..<frames {
                context.setFillColor(CGColor(red: CGFloat(frame) / 4, green: 0.5, blue: 0, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
                CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
            }
            #expect(CGImageDestinationFinalize(destination))
            return target
        }

        func assetNames() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: assets.path).sorted() }
    }

    /// Made for each test and deleted after it.
    private let folder = Folder()

    init() throws { try FileManager.default.createDirectory(at: folder.assets, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder.url) }

    private func fixture(decoration: AvatarDecoration? = nil, nameplate: Nameplate? = nil) -> User {
        User(id: Self.user, username: "fixture", displayName: "Fixture", avatarHue: 0,
             avatarDecoration: decoration, nameplate: nameplate)
    }

    // MARK: Storage

    @Test func aMissingFileIsAnEmptyStore() throws {
        let store = LocalCosmeticsStore(directory: folder.url)
        #expect(store.overrides.isEmpty)
        #expect(store.lastError == nil)
    }

    @Test func everySlotIsReadFromFilesAndLinks() async throws {
        for name in ["banner-01.png", "nameplate-01.png", "nameplate-01.gif", "back.png", "front.png"] {
            try folder.image("LocalCosmetics/\(name)")
        }
        try Data("""
        {"version": 1, "users": {"\(Self.user)": {
          "banner": {"file": "banner-01.png"},
          "avatarDecoration": {"url": "https://cdn.discordapp.com/avatar-decoration-presets/a_1.png?size=96&passthrough=false", "asset": "a_1", "sku": 7},
          "nameplate": {"file": "nameplate-01.png", "animatedFile": "nameplate-01.gif", "palette": "sky", "label": "Mine"},
          "profileEffect": {"sku": 1234567890123456789, "layers": [{"file": "front.png", "z": 1}, {"file": "back.png", "z": 0}]}
        }, "not-an-id": {}}}
        """.utf8).write(to: folder.json)
        let store = LocalCosmeticsStore(directory: folder.url)

        #expect(store.lastError == nil)
        #expect(Array(store.overrides.keys) == [Self.user])
        #expect(store.activeSlots(for: Self.user) == LocalCosmeticsStore.Slot.allCases)
        let banner = try #require(store.banner(for: Self.user))
        #expect(LocalCosmeticsStore.assetName(banner.url) == "banner-01.png")
        #expect(!banner.isAnimated)

        let decoration = try #require(store.avatarDecoration(for: Self.user))
        #expect(decoration.url.absoluteString == "https://cdn.discordapp.com/avatar-decoration-presets/a_1.png?size=96")
        #expect(decoration.asset == "a_1" && decoration.sku == 7)
        #expect(decoration.isAnimated, "an a_ preset moves unless the file says otherwise")

        let nameplate = try #require(store.nameplate(for: Self.user))
        #expect(nameplate.palette == .sky && nameplate.label == "Mine")
        #expect(nameplate.animatedURL.flatMap(LocalCosmeticsStore.assetName) == "nameplate-01.gif")

        // Layers of its own need no loader, and the catalog is not asked.
        let effect = try #require(await store.profileEffect(for: Self.user, equipped: 5, load: { _ in Issue.record("asked"); return nil }))
        #expect(effect.sku == 1_234_567_890_123_456_789)
        #expect(effect.layers.map { LocalCosmeticsStore.assetName($0.url) } == ["back.png", "front.png"])
    }

    @Test func aSavedOverrideReloadsUnchangedAndKeepsUnknownKeys() throws {
        try Data(#"{"users": {"typo": {"banner": {"url": "https://cdn.discordapp.com/banners/1/a.png"}}}}"#.utf8).write(to: folder.json)
        let store = LocalCosmeticsStore(directory: folder.url)
        let file = try store.importImage(from: folder.image("mine.png"), slot: .banner).file
        let value = LocalCosmeticOverride(
            banner: LocalCosmeticImage(file: file),
            nameplate: LocalCosmeticImage(url: "https://cdn.discordapp.com/n.png", palette: "berry"),
            profileEffect: LocalCosmeticEffect(sku: .max))
        #expect(store.set(value, for: Self.user))

        #expect(LocalCosmeticsStore(directory: folder.url).overrides == [Self.user: value])
        #expect(try String(contentsOf: folder.json, encoding: .utf8).contains("typo"))
    }

    @Test func removingAUserDeletesOnlyUnusedImports() throws {
        try folder.image("LocalCosmetics/banner-by-hand.png")
        let store = LocalCosmeticsStore(directory: folder.url)
        let source = try folder.image("mine.png")
        let shared = try store.importImage(from: source, slot: .banner).file
        let own = try store.importImage(from: source, slot: .nameplate).file
        store.set(LocalCosmeticOverride(banner: .init(file: shared), nameplate: .init(file: own)), for: Self.user)
        store.set(LocalCosmeticOverride(banner: .init(file: shared)), for: 2)
        #expect(try folder.assetNames().count == 3)

        #expect(store.remove(for: Self.user))
        #expect(Array(store.overrides.keys) == [2])
        #expect(try folder.assetNames() == [shared, "banner-by-hand.png"].sorted())

        // An import from an editor closed without saving goes too.
        _ = try store.importImage(from: source, slot: .banner)
        store.discardUnsavedImports()
        #expect(try folder.assetNames() == [shared, "banner-by-hand.png"].sorted())
    }

    @Test func aBrokenFileIsReportedAndNeverOverwritten() throws {
        let store = LocalCosmeticsStore(directory: folder.url)
        let file = try store.importImage(from: folder.image("mine.png"), slot: .banner).file
        store.set(LocalCosmeticOverride(banner: .init(file: file)), for: Self.user)
        let broken = Data(#"{"users": {"#.utf8)
        try broken.write(to: folder.json)

        // Broken by hand while the app runs: the change is refused before anything is written.
        #expect(!store.remove(for: Self.user))
        store.discardUnsavedImports()
        #expect(store.lastError != nil)
        #expect(store.banner(for: Self.user) != nil, "what was loaded stays")
        #expect(try Data(contentsOf: folder.json) == broken)
        #expect(try folder.assetNames() == [file])
        #expect(LocalCosmeticsStore(directory: folder.url).overrides.isEmpty)

        try FileManager.default.removeItem(at: folder.json)
        #expect(store.reload())
        #expect(store.lastError == nil)
    }

    @Test func aFileMissingForAMomentCostsNoImages() throws {
        let store = LocalCosmeticsStore(directory: folder.url)
        let source = try folder.image("mine.png")
        let saved = try store.importImage(from: source, slot: .banner).file
        store.set(LocalCosmeticOverride(banner: .init(file: saved)), for: Self.user)
        store.discardUnsavedImports()
        let backup = folder.url.appending(path: "backup.json")
        try FileManager.default.moveItem(at: folder.json, to: backup)

        // An editor opened, closed, and another user saved while the file is away.
        _ = try store.importImage(from: source, slot: .banner)
        store.reload()
        store.discardUnsavedImports()
        store.set(LocalCosmeticOverride(profileEffect: .init(sku: 4)), for: 2)
        #expect(try folder.assetNames() == [saved])

        try FileManager.default.removeItem(at: folder.json)
        try FileManager.default.moveItem(at: backup, to: folder.json)
        store.reload()
        #expect(store.banner(for: Self.user) != nil)
    }

    @Test func aMisspelledCosmeticIsNamedInsteadOfLost() throws {
        for (entry, place) in [
            (#""avatar_decoration": {"url": "https://cdn.discordapp.com/a.png"}"#, "(users.5.avatar_decoration)"),
            (#""nameplate": {"file": "a.png", "pallete": "sky"}"#, "(users.5.nameplate.pallete)"),
            (#""profileEffect": {"layers": [{"file": "a.png"}, {"fil": "b.png"}]}"#, "(users.5.profileEffect.layers.1.fil)"),
            (#""banner": {"file": 5}"#, "(users.5.banner.file)"),
        ] {
            let text = #"{"users": {"5": {"# + entry + "}}}"
            try Data(text.utf8).write(to: folder.json)
            let store = LocalCosmeticsStore(directory: folder.url)
            #expect(try #require(store.lastError).contains(place))
            #expect(!store.set(LocalCosmeticOverride(profileEffect: .init(sku: 4)), for: Self.user))
            #expect(try String(contentsOf: folder.json, encoding: .utf8) == text)
        }
        // An explicit null is an absent value, not a mistake.
        try Data(#"{"users": {"5": {"banner": null, "profileEffect": {"sku": 3}}}}"#.utf8).write(to: folder.json)
        #expect(LocalCosmeticsStore(directory: folder.url).lastError == nil)
    }

    @Test func aChangeKeepsEditsMadeByHand() throws {
        let store = LocalCosmeticsStore(directory: folder.url)
        try Data(#"{"users": {"9": {"profileEffect": {"sku": 3}}}}"#.utf8).write(to: folder.json)
        store.set(LocalCosmeticOverride(profileEffect: .init(sku: 4)), for: Self.user)
        #expect(Set(store.overrides.keys) == [9, Self.user])
    }

    // MARK: Images

    @Test func imagesAreCopiedAndOthersRefused() async throws {
        let store = LocalCosmeticsStore(directory: folder.url)
        let still = try store.importImage(from: folder.image("a.png"), slot: .banner)
        #expect(!still.isAnimated)
        #expect(try store.importImage(from: folder.image("b.gif", type: .gif, frames: 3), slot: .banner).isAnimated)
        // Discord serves animated decorations as .png, so the extension alone does not tell.
        #expect(try store.importImage(from: folder.image("c.png", frames: 3), slot: .avatarDecoration).isAnimated)

        let text = folder.url.appending(path: "fake.png")
        try Data("not an image".utf8).write(to: text)
        #expect(throws: LocalCosmeticsStore.Failure.unreadable) { try store.importImage(from: text, slot: .banner) }
        #expect(throws: LocalCosmeticsStore.Failure.unsupported) { try store.importImage(from: folder.json, slot: .banner) }
        let large = folder.url.appending(path: "large.png")
        #expect(FileManager.default.createFile(atPath: large.path, contents: nil))
        try FileHandle(forWritingTo: large).truncate(atOffset: UInt64(LocalCosmeticsStore.sizeLimit) + 1)
        #expect(throws: LocalCosmeticsStore.Failure.tooLarge) { try store.importImage(from: large, slot: .banner) }

        // The pipeline draws the copy without an account, from this folder only.
        let url = try #require(store.source(file: still.file, url: nil))
        let request = MediaRequest(url: url, maxPixel: 64, animated: false)
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in Issue.record("requested"); return nil },
                                     localCosmetics: folder.assets)
        #expect(await pipeline.image(request) != nil)
        #expect(pipeline.cached(request) != nil)
        let elsewhere = MediaPipeline(diskCache: false, localCosmetics: folder.url.appending(path: "other"))
        #expect(await elsewhere.image(request) == nil)
    }

    @Test func aReplacedFileGetsANewAddress() throws {
        let file = try folder.image("LocalCosmetics/mine.png")
        let store = LocalCosmeticsStore(directory: folder.url)
        store.set(LocalCosmeticOverride(banner: .init(file: "mine.png")), for: Self.user)
        let before = try #require(store.banner(for: Self.user))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: file.path)
        store.reload()
        let after = try #require(store.banner(for: Self.user))
        #expect(MediaRequest(url: before.url, maxPixel: 64, animated: false) != MediaRequest(url: after.url, maxPixel: 64, animated: false))
    }

    @Test func nothingOutsideTheFolderIsReachable() throws {
        try folder.image("secret.png")
        try FileManager.default.createSymbolicLink(at: folder.assets.appending(path: "link.png"),
                                                   withDestinationURL: folder.url.appending(path: "secret.png"))
        let store = LocalCosmeticsStore(directory: folder.url)
        for name in ["../secret.png", "/etc/passwd", "..", ".hidden.png", "link.png", "gone.png", "local-cosmetics.json", ""] {
            #expect(store.source(file: name, url: nil) == nil, "\(name)")
        }
        let scheme = MediaPipeline.localCosmeticScheme
        for text in ["\(scheme)://../secret.png", "\(scheme):///etc/passwd", "\(scheme)://a.png/../../secret.png",
                     "\(scheme)://%2e%2e%2fsecret.png", "\(scheme)://.hidden.png", "\(scheme)://notes.txt", "file:///tmp/a.png"] {
            guard let url = URL(string: text) else { continue }
            #expect(!MediaPipeline.allowed(url), "\(text)")
            #expect(LocalCosmeticsStore.assetData(for: url, in: folder.assets) == nil, "\(text)")
        }
        #expect(MediaPipeline.allowed(try #require(URL(string: "\(scheme)://banner-01.png"))))
    }

    @Test func onlyDiscordLinksAreAccepted() throws {
        for text in ["", "not a url", "http://cdn.discordapp.com/a.png", "file:///tmp/a.png", "https://example.com/a.png",
                     "https://i.scdn.co/image/abc", "\(MediaPipeline.localCosmeticScheme)://a.png"] {
            #expect(LocalCosmeticsStore.remoteURL(text) == nil, "\(text)")
        }
        #expect(LocalCosmeticsStore.remoteURL(" https://cdn.discordapp.com/banners/1/a.png\n") != nil)
        _ = MockDiscordClient()  // Turns mock artwork on, as the demo mode does.
        #expect(LocalCosmeticsStore.remoteURL("panecord-mock://image/banner?hue=0.5") != nil)
    }

    @Test func aBadAnimatedLinkOnlyLosesTheAnimation() throws {
        let store = LocalCosmeticsStore(directory: folder.url)
        store.set(LocalCosmeticOverride(nameplate: .init(url: "https://cdn.discordapp.com/n.png", palette: "unknown",
                                                         animatedUrl: "http://example.com/n.gif")), for: Self.user)
        let nameplate = try #require(store.nameplate(for: Self.user))
        #expect(nameplate.animatedURL == nil)
        #expect(nameplate.palette == NameplatePalette.none)
    }

    // MARK: Drawing

    @Test func anOverrideReplacesWhatTheAccountReports() throws {
        let store = LocalCosmeticsStore(directory: folder.url)
        let remote = try #require(URL(string: "https://cdn.discordapp.com/original.png"))
        let decorated = fixture(decoration: AvatarDecoration(asset: "original", sku: 1, url: remote, isAnimated: false),
                                nameplate: Nameplate(asset: "original", sku: 1, label: "", palette: .none, url: remote))
        #expect(decorated.shownDecoration(local: store)?.asset == "original")

        let link = "https://cdn.discordapp.com/mine.png"
        store.set(LocalCosmeticOverride(avatarDecoration: .init(url: link), nameplate: .init(url: link)), for: Self.user)
        for user in [decorated, fixture()] {
            #expect(user.shownDecoration(local: store)?.url.absoluteString == link)
            #expect(user.shownNameplate(local: store)?.url.absoluteString == link)
        }

        store.remove(for: Self.user)
        #expect(decorated.shownDecoration(local: store)?.asset == "original")
        #expect(decorated.shownNameplate(local: store)?.asset == "original")
        #expect(fixture().shownDecoration(local: store) == nil)
    }

    @Test func aLocalEffectSKUIsReadFromTheCatalog() async throws {
        let service = MockDiscordClient()
        let layer = ProfileEffectLayer(url: try #require(URL(string: "https://cdn.discordapp.com/a.png")), z: 0)
        for sku: Snowflake in [20, 30] { await service.setProfileEffect(ProfileEffect(sku: sku, layers: [layer]), sku: sku) }
        let model = AppModel(service: service)
        let store = LocalCosmeticsStore(directory: folder.url)
        let load: (Snowflake) async -> ProfileEffect? = { await model.loadProfileEffect($0) }

        #expect(await store.profileEffect(for: Self.user, equipped: 20, load: load)?.sku == 20)
        store.set(LocalCosmeticOverride(profileEffect: .init(sku: 30)), for: Self.user)
        #expect(await store.profileEffect(for: Self.user, equipped: 20, load: load)?.sku == 30)
        store.remove(for: Self.user)
        #expect(await store.profileEffect(for: Self.user, equipped: nil, load: load) == nil)
    }

    // MARK: Editor

    @Test func aNewPictureReplacesWhatDescribedTheOldOne() throws {
        var draft = LocalCosmeticsDraft(editing: Self.user, value: LocalCosmeticOverride(
            nameplate: .init(url: "https://cdn.discordapp.com/n.png", animated: false, palette: "sky", animatedUrl: "https://cdn.discordapp.com/n.gif"),
            profileEffect: .init(sku: 9, layers: [.init(file: "one.png", z: 4), .init(file: "two.png", z: 5)])))
        draft.pick(file: "new.png", isAnimated: false, for: .profileEffect)
        #expect(draft.value.profileEffect == .init(layers: [.init(file: "new.png")]))
        draft.effectSKU = nil
        #expect(draft.isSet(.profileEffect), "emptying the SKU field keeps the picture")
        draft.effectSKU = 9
        #expect(draft.value.profileEffect == .init(sku: 9), "a SKU replaces the picture drawn before it")
        draft.clear(.profileEffect)
        #expect(!draft.isSet(.profileEffect))
        let link = "https://cdn.discordapp.com/other.gif"
        draft.pick(link: link, for: .nameplate)
        #expect(draft.value.nameplate == LocalCosmeticImage(url: link, palette: "sky"))
        draft.pick(file: "new.png", isAnimated: false, for: .nameplate)
        #expect(draft.value.nameplate == LocalCosmeticImage(file: "new.png", animated: false, palette: "sky"),
                "the old animation does not play over the new picture")
        #expect(draft.canSave)

        draft[.banner] = LocalCosmeticImage(url: "https://example.com/a.png")
        #expect(!draft.canSave)

        var new = LocalCosmeticsDraft()
        new.userID = Self.user
        #expect(!new.canSave, "an empty new override saves nothing")
        new.effectSKU = 9
        #expect(new.canSave)
        #expect(new.applied(to: draft.value).nameplate == draft.value.nameplate, "adding to a user keeps the rest")
        #expect(new.applied(to: nil) == new.value)
    }

    @Test func savingAnEditKeepsWhatChangedInTheFileMeanwhile() {
        let opened = LocalCosmeticOverride(banner: .init(file: "old.png"), nameplate: .init(file: "plate.png"))
        var draft = LocalCosmeticsDraft(editing: Self.user, value: opened)
        draft.clear(.nameplate)
        let byHand = LocalCosmeticOverride(banner: .init(file: "new.png"), nameplate: .init(file: "plate.png"), profileEffect: .init(sku: 7))
        #expect(draft.applied(to: byHand) == LocalCosmeticOverride(banner: .init(file: "new.png"), profileEffect: .init(sku: 7)))

        // A text field writing its own text back does not drop layers written next to a SKU.
        let both = LocalCosmeticOverride(profileEffect: .init(sku: 7, layers: [.init(file: "a.png")]))
        var untouched = LocalCosmeticsDraft(editing: Self.user, value: both)
        untouched.effectSKU = 7
        #expect(untouched.value == both)
    }

    // MARK: Official catalog

    private func shop() throws -> (collections: [ShopCollection], decoration: AvatarDecoration, nameplate: Nameplate) {
        let cdn = "https://cdn.discordapp.com/"
        let decoration = AvatarDecoration(asset: "a_1f", sku: 11, url: try #require(URL(string: cdn + "avatar-decoration-presets/a_1f.png")), isAnimated: true)
        let nameplate = Nameplate(asset: "nameplates/fox/", sku: 13, label: "Fox", palette: .bubbleGum,
                                  url: try #require(URL(string: cdn + "assets/collectibles/nameplates/fox/static.png")),
                                  animatedURL: URL(string: cdn + "media/v1/collectibles-shop/13/animated"))
        let collections = [
            ShopCollection(id: 1, name: "Fantasy", summary: "", banner: URL(string: cdn + "app-assets/1/bg.png"), items: [
                ShopItem(id: 20, name: "Fantasy Bundle", summary: "", cosmetics: [.decoration(decoration), .effect(sku: 12, preview: nil)]),
                ShopItem(id: 11, name: "Halo", summary: "", cosmetics: [.decoration(decoration)]),
            ]),
            ShopCollection(id: 2, name: "Forest", summary: "", items: [
                ShopItem(id: 13, name: "Fox", summary: "", cosmetics: [.nameplate(nameplate)]),
                ShopItem(id: 11, name: "Halo again", summary: "", cosmetics: [.decoration(decoration)]),
            ]),
        ]
        return (collections, decoration, nameplate)
    }

    @Test func theCatalogListsEachCosmeticOnceUnderItsOwnName() throws {
        let shop = try shop().collections
        func names(_ slot: LocalCosmeticsStore.Slot, _ query: String = "") -> [String] {
            CatalogSection.sections(for: slot, in: shop, matching: query).flatMap(\.choices).map(\.name)
        }
        #expect(names(.avatarDecoration) == ["Halo"])
        #expect(names(.profileEffect) == ["Fantasy Bundle"], "sold only in a bundle, so it goes by the bundle's name")
        #expect(names(.nameplate) == ["Fox"])
        #expect(names(.banner) == ["Fantasy"])
        #expect(names(.nameplate, "forest") == ["Fox"], "a collection's name finds its items")
        #expect(names(.nameplate, "halo").isEmpty)
    }

    @Test func anOfficialCosmeticDrawsAsDiscordsOwnAfterASave() async throws {
        let (_, decoration, nameplate) = try shop()
        let banner = try #require(URL(string: "https://cdn.discordapp.com/app-assets/1/bg.png"))
        var draft = LocalCosmeticsDraft()
        draft.userID = Self.user
        for cosmetic: ShopCosmetic in [.banner(banner), .decoration(decoration), .nameplate(nameplate), .effect(sku: 12, preview: nil)] {
            draft.pick(cosmetic)
            #expect(draft.isSet(cosmetic.slot))
        }
        #expect(draft.canSave)
        LocalCosmeticsStore(directory: folder.url).set(draft.value, for: Self.user)

        let store = LocalCosmeticsStore(directory: folder.url)
        #expect(store.banner(for: Self.user)?.url == banner)
        #expect(store.avatarDecoration(for: Self.user) == decoration)
        #expect(store.nameplate(for: Self.user) == nameplate)
        #expect(store.look(draft.value).effect == .catalog(12))
    }
}
