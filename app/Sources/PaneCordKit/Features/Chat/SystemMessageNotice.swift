import Foundation

/// Fill tokens in the localized template once. Names and channel text are always literal.
enum SystemMessageNotice {
    static func profileURL(_ id: Snowflake) -> URL? {
        id == 0 ? nil : URL(string: "panecord-mention://user/\(id)")
    }

    static func text(_ message: Message, names: [Snowflake: String], links: Bool) -> AttributedString {
        let recipient = message.systemRecipient
        let key: String
        switch message.kind {
        case 1: key = "chat.system.groupAdd"
        case 2: key = recipient?.id == message.author.id ? "chat.system.groupLeft" : "chat.system.groupRemove"
        case 3: key = "chat.system.call"
        case 4: key = "chat.system.rename"
        case 5: key = "chat.system.icon"
        case 6: key = "chat.system.pin"
        case 7:
            let ms = max(0, message.timestamp.timeIntervalSince1970 * 1000).rounded()
            let variant = ms.isFinite ? Int(ms.truncatingRemainder(dividingBy: 13)) : 0
            key = "chat.system.join.\(variant)"
        case 8: key = "chat.system.boost"
        case 9...11: key = "chat.system.boostTier"
        case 12: key = "chat.system.follow"
        case 18: key = "chat.system.thread"
        default: return AttributedString(message.systemText ?? "")
        }

        func person(_ name: String, _ id: Snowflake?) -> AttributedString {
            var text = AttributedString(name)
            if links, let id { text.link = profileURL(id) }
            return text
        }
        let author = person(names[message.author.id] ?? message.author.displayName, message.author.id)
        let target = recipient.map { user in
            person(names[user.id] ?? (user.name.isEmpty ? String(user.id) : user.name), user.id)
        } ?? AttributedString(LocalizedString.string("chat.system.someone"))
        var output = AttributedString()
        var rest = LocalizedString.string(key)[...]
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            output.append(AttributedString(String(rest[..<open])))
            switch rest[open...close] {
            case "{actor}": output.append(author)
            case "{target}": output.append(target)
            case "{value}": output.append(AttributedString(message.content))
            case "{tier}": output.append(AttributedString(String(message.kind - 8)))
            default: output.append(AttributedString(String(rest[open...close])))
            }
            rest = rest[rest.index(after: close)...]
        }
        output.append(AttributedString(String(rest)))
        return output
    }
}
