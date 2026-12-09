import AppKit
import CoreText
import Observation

/// Fonts the person imported, copied into the app's own folder and registered for this process
/// only, so nothing is installed system-wide.
@MainActor @Observable
public final class FontLibrary {
    public static let shared = FontLibrary()

    public enum Role: String, CaseIterable, Sendable, Identifiable {
        case text, code
        public var id: String { rawValue }
    }

    public struct Face: Codable, Hashable, Sendable {
        public var file: String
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

    init(directory: URL? = nil, defaults: UserDefaults = .standard, typography: Typography? = nil) {
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "PaneCord/Fonts")
        self.defaults = defaults
        self.typography = typography ?? .shared
        for role in Role.allCases {
            guard let data = defaults.data(forKey: Self.key(role)),
                  let face = try? JSONDecoder().decode(Face.self, from: data),
                  register(self.directory.appending(path: face.file)).contains(face.postScriptName)
            else { continue }
            faces[role] = face
        }
        publish()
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
        guard let name = register(target).first else {
            try? FileManager.default.removeItem(at: target)
            throw Failure.unreadable
        }
        let display = CTFontCopyDisplayName(CTFontCreateWithName(name as CFString, 12, nil)) as String
        remove(role)
        let face = Face(file: file, postScriptName: name, displayName: display)
        faces[role] = face
        if let data = try? JSONEncoder().encode(face) { defaults.set(data, forKey: Self.key(role)) }
        publish()
    }

    /// Back to the system font.
    public func remove(_ role: Role) {
        guard let face = faces.removeValue(forKey: role) else { return }
        defaults.removeObject(forKey: Self.key(role))
        let url = directory.appending(path: face.file)
        CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        try? FileManager.default.removeItem(at: url)
        publish()
    }

    /// Registers a file and returns the PostScript names of the faces in it.
    private func register(_ url: URL) -> [String] {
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

    private static func key(_ role: Role) -> String { "PaneCord.font.\(role.rawValue)" }
}
