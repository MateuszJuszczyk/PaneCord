import Foundation

/// The callback response `POST /interactions` returns, classified for the client. The gateway
/// never delivers an ephemeral message, so the client renders that one itself.
public enum InteractionResponse: Equatable, Sendable {
    /// A message the command answered with. `embeds` counts the embeds the body carried.
    case message(content: String, embeds: Int, ephemeral: Bool)
    /// The command acknowledged and answers later through the gateway.
    case deferred
    /// The command opened a modal form, which the client renders and submits itself.
    case modal(ModalForm)
    /// The command answered an autocomplete query.
    case autocomplete
    /// A response this build does not classify, including a body that is not JSON.
    case unknown

    /// Discord's interaction callback types.
    private enum CallbackType: Int {
        case channelMessageWithSource = 4
        case deferredChannelMessage = 5
        case deferredUpdateMessage = 6
        case updateMessage = 7
        case autocompleteResult = 8
        case modal = 9
    }

    /// The bit `data.flags` sets for a message only the invoking user can see.
    static let ephemeralFlag = 64

    /// Classifies one callback body. An empty body has nothing to classify and returns nil;
    /// every other body classifies, with `.unknown` for anything this build does not know.
    /// The interaction context supplies the ids a modal submit needs, because the callback
    /// body does not repeat them.
    public static func parse(_ body: String, application: Snowflake = 0, channel: Snowflake = 0,
                             guild: Snowflake? = nil) -> InteractionResponse? {
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let rawType = root["type"] as? Int,
              let type = CallbackType(rawValue: rawType) else { return .unknown }
        let payload = root["data"] as? [String: Any]
        switch type {
        case .channelMessageWithSource, .updateMessage:
            // A message callback without a payload carries nothing to show.
            guard let payload else { return .unknown }
            let flags = payload["flags"] as? Int ?? 0
            return .message(content: payload["content"] as? String ?? "",
                            embeds: (payload["embeds"] as? [Any])?.count ?? 0,
                            ephemeral: flags & ephemeralFlag != 0)
        case .deferredChannelMessage, .deferredUpdateMessage:
            return .deferred
        case .modal:
            guard let form = ModalForm.parse(payload, application: application, channel: channel,
                                             guild: guild) else { return .unknown }
            return .modal(form)
        case .autocompleteResult:
            return .autocomplete
        }
    }
}

/// One line the client renders itself because the gateway will not deliver it: an ephemeral
/// command answer, or the notice that a command opened a form this build cannot show.
public struct InteractionNotice: Equatable, Sendable {
    /// The channel the command ran in. The composer shows the notice only in that channel.
    public var channel: Snowflake
    public var text: String
    /// True when only the invoking account can see the answer.
    public var ephemeral: Bool

    public init(channel: Snowflake, text: String, ephemeral: Bool) {
        self.channel = channel
        self.text = text
        self.ephemeral = ephemeral
    }
}
