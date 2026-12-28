import Foundation

/// Locates PaneCordKit's resource bundle in both an installed `.app` and an
/// unbundled build or test run.
///
/// `Bundle.module`'s generated accessor on older SwiftPM versions looks only next
/// to the main bundle and at the build directory, not in `Contents/Resources`,
/// where a signed app bundle must keep its resources. Prefer the main bundle's
/// resource directory so a release app never depends on the build directory.
enum PaneCordResourceBundle {
    static let bundle: Bundle = {
        if let resources = Bundle.main.resourceURL,
           let bundle = Bundle(url: resources.appendingPathComponent("PaneCord_PaneCordKit.bundle")) {
            return bundle
        }
        return Bundle.module
    }()
}
