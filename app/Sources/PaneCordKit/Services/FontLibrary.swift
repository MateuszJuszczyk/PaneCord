import AppKit
import CoreText
import Observation

/// The fonts the person chose: ones already installed on the Mac, or files copied into the app's
/// own folder and registered for this process only, so nothing is installed system-wide.
@MainActor @Observable
public final class FontLibrary {
    /// Registers saved fonts on a background task so CoreText work never blocks launch;
    /// `Typography.shared` switches to them once they are in.
    public static let shared = FontLibrary(registersInBackground: true)

    public enum Role: String, CaseIterable, Sendable, Identifiable {
        case text, code
        public var id: String { rawValue }
    }

    public struct Face: Codable, Hashable, Sendable {
        /// The copied file's name, or nil for a font installed on the Mac.
        public var file: String?
        public var postScriptName: String
        public var displayName: String
    }

    public enum Failure: Error, Equatable {
        case unsupported, tooLarge, unreadable

        public var message: String {
            switch self {
            case .unsupported: LocalizedString.string("fonts.error.type")
            case .tooLarge: LocalizedString.string("fonts.error.size")
            case .unreadable: LocalizedString.string("fonts.error.unreadable")
            }
        }
    }

    static let sizeLimit = 20 * 1024 * 1024

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let typography: Typography
    public private(set) var faces: [Role: Face] = [:]

    init(directory: URL? = nil, defaults: UserDefaults = .standard, typography: Typography? = nil, registersInBackground: Bool = false) {
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "PaneCord/Fonts")
        self.defaults = defaults
        self.typography = typography ?? .shared
        var saved: [(Role, Face)] = []
        for role in Role.allCases {
            guard let data = defaults.data(forKey: Self.key(role)),
                  let face = try? JSONDecoder().decode(Face.self, from: data) else { continue }
            saved.append((role, face))
        }
        guard !saved.isEmpty else { return }
        let folder = self.directory
        guard registersInBackground else {
            for (role, face) in saved where Self.isAvailable(face, in: folder) { faces[role] = face }
            publish()
            return
        }
        let pending = saved
        Task { [weak self] in
            let registered = await Task.detached(priority: .userInitiated) {
                pending.filter { Self.isAvailable($0.1, in: folder) }
            }.value
            guard let self else { return }
            // A face imported or removed meanwhile wins over the launch registration.
            for (role, face) in registered where faces[role] == nil && defaults.data(forKey: Self.key(role)) != nil { faces[role] = face }
            publish()
        }
    }

    /// Copies, registers and selects the font in `url` for `role`.
    public func importFont(from url: URL, for role: Role) throws {
        let type = url.pathExtension.lowercased()
        guard type == "ttf" || type == "otf" else { throw Failure.unsupported }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Failure.unreadable }
        guard size <= Self.sizeLimit else { throw Failure.tooLarge }
        // A fresh name per import, so replacing a file never changes a registered one in place.
        let file = "\(role.rawValue)-\(UUID().uuidString).\(type)"
        let target = directory.appending(path: file)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: target)
        } catch {
            throw Failure.unreadable
        }
        guard let name = Self.register(target).first else {
            try? FileManager.default.removeItem(at: target)
            throw Failure.unreadable
        }
        let display = CTFontCopyDisplayName(CTFontCreateWithName(name as CFString, 12, nil)) as String
        select(Face(file: file, postScriptName: name, displayName: display), for: role)
    }

    /// Font families installed on the Mac. Imported files are left out: they are listed as
    /// imports, and choosing one here would delete the copy it needs.
    public func installedFamilies() -> [String] {
        let imported = Set(faces.values.filter { $0.file != nil }
            .compactMap { NSFont(name: $0.postScriptName, size: 12)?.familyName })
        let folder = directory.standardizedFileURL.path + "/"
        return NSFontManager.shared.availableFontFamilies.filter { family in
            guard !family.hasPrefix(".") else { return false }
            guard imported.contains(family), let font = Self.regularFont(family) else { return true }
            let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL
            return url?.standardizedFileURL.path.hasPrefix(folder) != true
        }
    }

    /// Selects a font family installed on the Mac.
    public func selectInstalled(family: String, for role: Role) throws {
        guard let font = Self.regularFont(family) else { throw Failure.unreadable }
        select(Face(file: nil, postScriptName: font.fontName, displayName: family), for: role)
    }

    private static func regularFont(_ family: String) -> NSFont? {
        let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: 12)
        // An unknown family falls back to another font instead of failing.
        return font?.familyName == family ? font : nil
    }

    private func select(_ face: Face, for role: Role) {
        remove(role)
        faces[role] = face
        if let data = try? JSONEncoder().encode(face) { defaults.set(data, forKey: Self.key(role)) }
        publish()
    }

    /// Back to the system font.
    public func remove(_ role: Role) {
        guard let face = faces.removeValue(forKey: role) else { return }
        defaults.removeObject(forKey: Self.key(role))
        if let file = face.file {
            let url = directory.appending(path: file)
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
            try? FileManager.default.removeItem(at: url)
        }
        publish()
    }

    /// Whether a saved face can be used: its copied file registers, or it is still installed.
    nonisolated private static func isAvailable(_ face: Face, in folder: URL) -> Bool {
        guard let file = face.file else { return NSFont(name: face.postScriptName, size: 12) != nil }
        return register(folder.appending(path: file)).contains(face.postScriptName)
    }

    /// Registers a file and returns the PostScript names of the faces in it.
    nonisolated private static func register(_ url: URL) -> [String] {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              !descriptors.isEmpty else { return [] }
        var error: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
            // Already registered is fine; the names below still resolve.
            let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
            guard code == CTFontManagerError.alreadyRegistered.rawValue
                    || code == CTFontManagerError.duplicatedName.rawValue else { return [] }
        }
        return descriptors.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
    }

    private func publish() {
        typography.style.textFont = faces[.text]?.postScriptName
        typography.style.codeFont = faces[.code]?.postScriptName
    }

    nonisolated private static func key(_ role: Role) -> String { "PaneCord.font.\(role.rawValue)" }
}
