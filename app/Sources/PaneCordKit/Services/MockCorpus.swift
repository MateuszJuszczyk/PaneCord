enum MockCorpus {
    static let people: [(String, String)] = [
        ("maya", "Maya Chen"), ("oliver", "Oliver Brandt"), ("sofia", "Sofia Rossi"), ("kenji", "Kenji Watanabe"),
        ("amara", "Amara Okafor"), ("lukas", "Lukas Nowak"), ("zoe", "Zoë Laurent"), ("diego", "Diego Alvarez"),
        ("hana", "Hana Kim"), ("noah", "Noah Fischer"), ("ines", "Inês Costa"), ("arjun", "Arjun Mehta"),
        ("freya", "Freya Lindqvist"), ("tomas", "Tomás Herrera"), ("leila", "Leila Haddad"), ("max", "Max Becker"),
        ("yuki", "Yuki Tanaka"), ("ella", "Ella Johansson"), ("marek", "Marek Kowalski"), ("priya", "Priya Raman"),
        ("felix", "Felix Wagner"), ("nina", "Nina Petrova"), ("omar", "Omar Farouk"), ("clara", "Clara Moreau"),
        ("ravi", "Ravi Shankar"), ("lena", "Lena Vogel"), ("theo", "Théo Martin"), ("aiko", "Aiko Sato"),
        ("jonas", "Jonas Berg"), ("mila", "Mila Novak"), ("sam", "Sam Okoro"), ("iris", "Iris van Dijk"),
        ("pablo", "Pablo Ruiz"), ("eva", "Eva Horvat"), ("kai", "Kai Lehmann"), ("luna", "Luna García"),
        ("victor", "Victor Hugo"), ("anya", "Anya Sokolova"), ("glassbot", "Glass Bot"),
    ]

    static let short: [String] = [
        "good morning everyone 👋", "this looks amazing ✨", "lol", "agreed", "can confirm, same here",
        "just pushed a fix, mind giving it a spin?", "brb, coffee ☕️", "wait, really?", "that's wild",
        "ok this is actually huge", "I'll take a look after lunch", "nice catch!", "+1", "same 😅",
        "does anyone know if this works on macOS 26?", "the new glass sidebar is so clean", "shipping it 🚢",
        "haha yes", "thanks, that fixed it!", "who's around for a quick review?", "100%",
        "this is the way", "I think we should wait for the next beta", "back from the meetup, so many good talks",
        "honestly the scroll performance is the best part", "😂😂", "on it", "hmm, not sure about that one",
        "merged 🎉", "gm", "it's **finally** working", "have you tried turning it off and on again", "*chef's kiss*",
    ]

    static let long: [String] = [
        "I spent the evening profiling the message list and the biggest win was caching row heights per width. Scrolling 300 rows is now perfectly smooth on 120 Hz.",
        "Quick update: the gateway reconnect now uses exponential backoff with jitter, and resume works after the Mac wakes from sleep. Let me know if you see any 4004s.",
        "Reminder that the community call is tomorrow at 18:00 CET. We'll go through the roadmap, the new theme engine and answer questions from the forum.",
        "Hot take: translucent UI only works when the content layer stays opaque and readable. Glass belongs on the controls, not on the text you're trying to read.",
        "Does anyone have a good reference for how Discord handles `client_state` in IDENTIFY? The docs are pretty thin and I'd rather not guess.",
        "Photos from the weekend ride are up! The descent after the second climb was absolutely unreal, though my brakes would disagree.",
        "I've been playing with MeshGradient for backgrounds and it's surprisingly cheap. A 3×3 mesh with gentle colors looks fantastic behind the sidebar.",
        "Small PSA: if your build fails with a missing macro plugin, point SDKROOT at the 26 SDK. Saved me an hour of head scratching.",
    ]

    static let links: [String] = [
        "Worth a read: https://developer.apple.com/design/human-interface-guidelines/materials",
        "The UniFFI book covers async traits really well https://mozilla.github.io/uniffi-rs/",
        "New wallpaper drop 🌄 https://unsplash.com/collections/liquid",
        "Release notes are up: https://github.com/panecord/panecord/releases",
    ]

    static let code: [(String, String)] = [
        ("swift", "let glass = Glass.regular.tint(.accentColor)\nButton(\"Send\", action: send)\n    .buttonStyle(.glassProminent)"),
        ("rust", "pub async fn messages(&self, channel: u64, before: Option<u64>) -> Result<Vec<MessageView>> {\n    self.store.page(channel, before, 50).await\n}"),
        ("swift", "tableView.noteHeightOfRows(withIndexesChanged: visible)\nscrollView.contentView.scroll(to: anchor)"),
        ("bash", "export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk\nswift build -c release"),
        ("json", "{\n  \"op\": 2,\n  \"d\": { \"capabilities\": 30717, \"compress\": false }\n}"),
    ]

    static let mentionLines: [String] = [
        "%@ can you take a look at this when you get a sec?", "thanks %@, that was super helpful", "%@ you were right about the anchor bug",
        "pinging %@ for the release checklist", "%@ want to pair on this later?",
    ]

    static let replies: [String] = [
        "yes! exactly this", "not sure I follow, can you elaborate?", "just tried it, works for me", "fair point",
        "I'd argue the opposite actually", "ahh that explains it", "screenshot please 🙏", "love it",
    ]

    static let images: [String] = ["sunset.jpg", "screenshot.png", "IMG_2041.HEIC", "mockup-v3.png", "trail.jpg", "desk-setup.jpg"]
    static let emoji: [String] = ["👍", "❤️", "😂", "🔥", "🎉", "👀", "✨", "🙏", "💯", "🚀"]

    static let topics: [String: String] = [
        "welcome": "Start here — say hi and grab your roles",
        "announcements": "Official news and release notes",
        "rules": "Be kind, stay on topic, no spam",
        "general": "A little space for good conversations",
        "random": "Anything goes (within the rules)",
        "showcase": "Show off what you've been building",
        "help": "Ask questions, get answers",
        "dev-chat": "Core development discussion",
        "code-review": "Drop your PR links here",
        "releases": "Automated release feed",
        "off-topic": "Memes, music and everything else",
        "Town Hall": "Community Q&A and launch talks",
    ]

    /// Channels that ship with a slowmode, in seconds, so the composer cooldown is reachable in mock mode.
    static let slowmode: [String: Int] = [
        "announcements": 5,
        "releases": 60,
    ]
}
