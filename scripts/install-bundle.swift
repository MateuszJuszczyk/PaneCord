import Darwin
import Foundation

guard CommandLine.arguments.count == 3 else { exit(2) }
let staged = CommandLine.arguments[1]
let target = CommandLine.arguments[2]
let files = FileManager.default
let existing = files.fileExists(atPath: target)
if existing {
    let path = URL(fileURLWithPath: target)
    guard try path.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
          Bundle(url: path)?.bundleIdentifier == "app.panecord.PaneCord" else {
        throw CocoaError(.fileWriteFileExists)
    }
}
guard renamex_np(staged, target, existing ? UInt32(RENAME_SWAP) : UInt32(RENAME_EXCL)) == 0 else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}
