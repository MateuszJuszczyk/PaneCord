import SwiftUI

/// How a voice ping reads at a glance: green under 100 ms, yellow under 250 ms, red above.
enum VoicePingQuality: Equatable {
    case unknown, good, fair, poor

    init(milliseconds: Int?) {
        switch milliseconds {
        case nil: self = .unknown
        case let value? where value < 100: self = .good
        case let value? where value < 250: self = .fair
        default: self = .poor
        }
    }

    var color: Color {
        switch self {
        case .unknown: .secondary
        case .good: .green
        case .fair: .yellow
        case .poor: .red
        }
    }

    /// Bars of `cellularbars`, as a variable value.
    var level: Double {
        switch self {
        case .unknown: 0
        case .good: 1
        case .fair: 0.66
        case .poor: 0.33
        }
    }
}

/// The signal icon in the voice panel header. It opens the ping, server and encryption details.
struct VoiceConnectionInfoButton: View {
    let details: VoiceConnectionDetails
    let region: String?
    @State private var showsDetails = false

    var body: some View {
        let quality = VoicePingQuality(milliseconds: details.pingMilliseconds)
        Button { showsDetails.toggle() } label: {
            Image(systemName: "cellularbars", variableValue: quality.level)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(quality.color)
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
        .help(pingText)
        .accessibilityLabel(LocalizedString.string("voice.connection.title"))
        .accessibilityValue(pingText)
        .popover(isPresented: $showsDetails, arrowEdge: .bottom) { detailsView }
    }

    private var pingText: String {
        details.pingMilliseconds.map { LocalizedString.string("voice.connection.pingValue", $0) }
            ?? LocalizedString.string("voice.connection.measuring")
    }

    private var detailsView: some View {
        Form {
            LabeledContent(LocalizedString.string("voice.connection.ping"), value: pingText)
            if let region {
                LabeledContent(LocalizedString.string("voice.connection.region"), value: region)
            }
            if let endpoint = details.endpoint {
                LabeledContent(LocalizedString.string("voice.connection.server")) {
                    Text(endpoint).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
            }
            if let mode = details.encryptionMode {
                LabeledContent(LocalizedString.string("voice.connection.encryption"), value: mode)
            }
            LabeledContent(LocalizedString.string("voice.connection.e2ee"),
                           value: details.daveProtocol > 0
                               ? LocalizedString.string("voice.connection.e2eeOn", details.daveProtocol)
                               : LocalizedString.string("voice.connection.e2eeOff"))
            if let code = details.privacyCode {
                LabeledContent(LocalizedString.string("voice.connection.privacyCode")) {
                    Text(code).monospaced().textSelection(.enabled)
                }
                Text(LocalizedString.string("voice.connection.privacyCodeNote"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }
}
