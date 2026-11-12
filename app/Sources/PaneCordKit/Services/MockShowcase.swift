import Foundation

/// Curated rich-media messages appended to every mock `#showcase` channel, so mock mode
/// shows each rendering case (images, grids, spoilers, GIF, video, files, voice, embeds,
/// gifv, custom emoji, mentions, stickers, reactions, replies, forwards, system messages,
/// Components v2). All media is generated locally by `MockMedia`.
extension MockDiscordClient.World {
    func showcase(channel: Snowflake, after history: [Message], now: Date) -> [Message] {
        guard channels.values.joined().first(where: { $0.id == channel })?.name == "showcase" else { return [] }
        let people = participants[channel] ?? users
        let maya = people.first { $0 != me } ?? users[0]
        let kenji = people.dropFirst(2).first { $0 != me } ?? users[3]
        let bot = users.first { $0.isBot } ?? users.last!
        var time = (history.last?.timestamp ?? now).addingTimeInterval(30)
        var sequence: UInt64 = 0x20_0000
        var out: [Message] = []
        func emoji(_ name: String, _ id: Snowflake, hue: Double, animated: Bool = false) -> CustomEmoji {
            CustomEmoji(id: id, name: name, animated: animated, url: MockMedia.url("emoji", name, ["hue": "\(hue)", "animated": animated ? "1" : "0"]))
        }
        let heart = emoji("blobheart", 9001, hue: 0.95)
        let party = emoji("partyblob", 9002, hue: 0.12, animated: true)
        func image(_ name: String, _ w: Int, _ h: Int, hue: Double, style: String = "landscape", kind: String = "image") -> URL {
            MockMedia.url(kind, name, ["w": "\(w)", "h": "\(h)", "hue": "\(hue)", "style": style])
        }
        func attachment(_ name: String, _ w: Int?, _ h: Int?, url: URL?, type: String, size: Int = 480_000, spoiler: Bool = false, animated: Bool = false,
                        duration: Double? = nil, waveform: [UInt8] = []) -> Attachment {
            sequence += 1
            return Attachment(id: 7_000_000 + sequence, filename: name, width: w, height: h, placeholderHue: 0, url: url, proxyURL: url, contentType: type,
                              size: size, isSpoiler: spoiler, isAnimated: animated, durationSecs: duration, waveform: waveform)
        }
        @discardableResult
        func add(_ author: User, _ content: String = "", build: (inout Message) -> Void = { _ in }) -> Message {
            sequence += 1
            time = time.addingTimeInterval(14)
            var message = Message(id: SnowflakeCodec.make(date: time, sequence: sequence), channelID: channel, author: author, content: content, timestamp: time)
            build(&message)
            out.append(message)
            return message
        }

        add(kenji) { $0.kind = 7; $0.systemText = "\(kenji.displayName) just landed." }
        let photo = add(maya, "sunset from the ridge last night <:blobheart:9001>") {
            $0.customEmoji = [heart]
            $0.attachments = [attachment("ridge.jpg", 1600, 900, url: image("ridge", 1600, 900, hue: 0.58), type: "image/jpeg")]
            $0.reactions = [Reaction(emoji: "blobheart", count: 4, me: true, custom: heart), Reaction(emoji: "🔥", count: 2, me: false),
                            Reaction(emoji: "partyblob", count: 1, me: false, custom: party)]
        }
        add(kenji, "moodboard for the new theme") {
            $0.attachments = [
                attachment("glass-1.png", 1200, 1200, url: image("glass-1", 1200, 1200, hue: 0.62, style: "abstract"), type: "image/png"),
                attachment("glass-2.png", 900, 1400, url: image("glass-2", 900, 1400, hue: 0.8, style: "abstract"), type: "image/png"),
                attachment("grid.png", 1600, 1000, url: image("grid", 1600, 1000, hue: 0.12, style: "grid"), type: "image/png"),
            ]
        }
        add(maya, "ending of the finale, don't look 👀") {
            $0.attachments = [attachment("SPOILER_finale.png", 1280, 720, url: image("finale", 1280, 720, hue: 0.02), type: "image/png", spoiler: true)]
        }
        add(kenji) { $0.attachments = [attachment("loading.gif", 480, 270, url: image("loading", 480, 270, hue: 0.7, kind: "gif"), type: "image/gif", animated: true)] }
        add(maya, "screen recording of the scroll test") {
            $0.attachments = [attachment("scroll-test.mp4", 1280, 720, url: image("scroll-test", 1280, 720, hue: 0.5, kind: "video"), type: "video/mp4", size: 8_400_000)]
        }
        add(kenji, "logs + build") {
            $0.attachments = [attachment("crash-report.pdf", nil, nil, url: nil, type: "application/pdf", size: 238_112),
                              attachment("PaneCord-debug.zip", nil, nil, url: nil, type: "application/zip", size: 18_402_331)]
        }
        add(maya) {
            $0.flags = MessageFlags.voiceMessage
            let wave: [UInt8] = (0..<64).map { index in
                let phase = Double(index)
                let carrier = abs(sin(phase * 0.37))
                let envelope = 0.4 + 0.6 * abs(cos(phase * 0.11))
                let amplitude = 40.0 + 200.0 * carrier * envelope
                return UInt8(amplitude)
            }
            $0.attachments = [attachment("voice-message.ogg", nil, nil, url: nil, type: "audio/ogg", size: 52_000, duration: 14.6, waveform: wave)]
        }
        add(kenji, "great write-up on materials https://example.com/blog/liquid-glass") {
            $0.embeds = [Embed(kind: "article", url: URL(string: "https://example.com/blog/liquid-glass"), title: "Designing with Liquid Glass",
                               description: "How translucent **materials** keep content in focus while the desktop tints the window. Includes `NSVisualEffectView` tips.",
                               color: 0x5865F2, providerName: "Example Blog", authorName: "Design Team", authorURL: URL(string: "https://example.com/team"),
                               thumbnail: EmbedMedia(url: image("thumb", 400, 400, hue: 0.6, style: "abstract"), width: 400, height: 400))]
        }
        add(maya, "this talk is great https://www.youtube.com/watch?v=aqz-KE-bpKQ") {
            $0.embeds = [Embed(kind: "video", url: URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ"), title: "Big Buck Bunny 60fps 4K",
                               color: 0xFF0000, providerName: "YouTube", authorName: "Blender", authorURL: URL(string: "https://www.youtube.com/@BlenderOfficial"),
                               thumbnail: EmbedMedia(url: image("bunny", 1280, 720, hue: 0.3), width: 1280, height: 720),
                               video: EmbedMedia(url: URL(string: "https://www.youtube.com/embed/aqz-KE-bpKQ"), width: 1280, height: 720))]
        }
        add(kenji, "https://tenor.com/view/mock-party-gif-12345") {
            $0.hideContent = true
            $0.embeds = [Embed(kind: "gifv", url: URL(string: "https://tenor.com/view/mock-party-gif-12345"), providerName: "Tenor",
                               thumbnail: EmbedMedia(url: image("party", 498, 280, hue: 0.9, kind: "gif"), width: 498, height: 280),
                               video: EmbedMedia(url: image("party", 498, 280, hue: 0.9, kind: "video"), width: 498, height: 280))]
        }
        add(maya, "<a:partyblob:9002><:blobheart:9001>🎉") { $0.customEmoji = [party, heart] }
        add(kenji, "<@\(me.id)> can you check <#\(channel)> with <@&4242>? <a:partyblob:9002>") {
            $0.customEmoji = [party]
            $0.mentionsMe = true
            $0.mentionRefs = [MentionRef(kind: .user, id: me.id, name: me.displayName), MentionRef(kind: .channel, id: channel, name: "showcase"),
                              MentionRef(kind: .role, id: 4242, name: "Moderator", color: 0x23A55A)]
        }
        add(maya) {
            $0.stickers = [Sticker(id: 8001, name: "Hello", format: .png, url: MockMedia.url("sticker", "hello", ["hue": "0.55"])),
                           Sticker(id: 8002, name: "Wiggle", format: .gif, url: MockMedia.url("sticker", "wiggle", ["hue": "0.08", "animated": "1"])),
                           Sticker(id: 8003, name: "Lottie wave", format: .lottie, url: nil)]
        }
        add(kenji, "that colour grading though") {
            $0.reply = ReplyPreview(messageID: photo.id, author: photo.author, excerpt: "sunset from the ridge last night :blobheart:", hasMedia: true)
        }
        add(maya, "replying to something that's gone") {
            $0.reply = ReplyPreview(messageID: 1, author: User(id: 0, username: "", displayName: "", avatarHue: 0), excerpt: "", state: .deleted)
        }
        add(kenji) {
            $0.forward = ForwardedMessage(content: "new office plant just arrived 🌱", timestamp: now.addingTimeInterval(-86_400 * 2),
                                          attachments: [attachment("plant.jpg", 900, 1200, url: image("plant", 900, 1200, hue: 0.33), type: "image/jpeg")])
        }
        add(bot) {
            $0.embeds = [Embed(kind: "rich", url: URL(string: "https://example.com/releases/0.2"), title: "Release 0.2 is out",
                               description: "Rich media rendering lands today. Highlights below.", color: 0x23A55A,
                               timestamp: now.addingTimeInterval(-600), authorName: bot.displayName, footerText: "Release bot",
                               fields: [EmbedField(name: "Downloads", value: "1,204", inline: true), EmbedField(name: "Stars", value: "312", inline: true),
                                        EmbedField(name: "Issues closed", value: "48", inline: true), EmbedField(name: "Notes", value: "Embeds, GIFs, stickers and **more**.", inline: false)],
                               image: EmbedMedia(url: image("release-1", 1200, 800, hue: 0.45, style: "abstract"), width: 1200, height: 800),
                               images: (1...4).map { EmbedMedia(url: image("release-\($0)", 1200, 800, hue: 0.4 + Double($0) * 0.08, style: "abstract"), width: 1200, height: 800) })]
        }
        add(bot) {
            $0.flags = MessageFlags.componentsV2
            $0.attachments = [attachment("changelog.pdf", nil, nil, url: nil, type: "application/pdf", size: 96_000)]
            let thumb = EmbedMedia(url: image("cv2-thumb", 200, 200, hue: 0.75, style: "abstract"), width: 200, height: 200)
            $0.components = [
                MessageComponent(parent: nil, kind: 17, accentColor: 0xEB459E),
                MessageComponent(parent: 0, kind: 10, content: "## Weekly digest\nThree things shipped this week."),
                MessageComponent(parent: 0, kind: 9),
                MessageComponent(parent: 2, kind: 10, content: "**Media pipeline** now caches on disk and pauses animations offscreen."),
                MessageComponent(parent: 2, kind: 11, isAccessory: true, media: [ComponentMedia(media: thumb)]),
                MessageComponent(parent: 0, kind: 14, divider: true, spacing: 1),
                MessageComponent(parent: 0, kind: 12, media: [
                    ComponentMedia(media: EmbedMedia(url: image("cv2-a", 1200, 800, hue: 0.55), width: 1200, height: 800)),
                    ComponentMedia(media: EmbedMedia(url: image("cv2-b", 1200, 800, hue: 0.05, style: "grid"), width: 1200, height: 800), spoiler: true),
                ]),
                MessageComponent(parent: 0, kind: 13, attachmentIndex: 0),
                MessageComponent(parent: 0, kind: 1),
                MessageComponent(parent: 8, kind: 2, label: "Open changelog", url: URL(string: "https://example.com/changelog"), style: 5),
                MessageComponent(parent: 8, kind: 2, label: "Subscribe", style: 1),
            ]
        }
        add(kenji, "pinned the release notes") { $0.kind = 6; $0.systemText = "\(kenji.displayName) pinned a message to this channel." }
        return out
    }
}
