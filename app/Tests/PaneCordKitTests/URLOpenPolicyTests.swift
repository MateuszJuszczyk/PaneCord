import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

@Suite struct URLOpenPolicyTests {
    @MainActor private final class RoutingState {
        var launched: [URL] = []
        var destinations: [String] = []
        var approve = false
        var router: ExternalURLRouter?
    }

    @Test func validationTable() {
        for raw in ["https://example.com/a?q=b#c", "http://localhost:8080/", "HTTPS://example.com/", "https://127.0.0.1/", "https://[::1]/"] {
            let url = URL(string: raw)!
            #expect(URLOpenPolicy.decide(url) == .open(url), "\(raw)")
        }
        for raw in ["file:///tmp/test", "javascript:alert(1)", "data:text/plain,hi", "discord://test", "panecord-mock://test", "https://user:pass@example.com", "https://user@example.com", "https:///path", "https:example.com", "https://example.com:0/", "https://example.com:65536/", "https://-bad.example/", "https://example..com/", "https://example.com/%0a", "mailto:", "mailto:invalid"] {
            #expect(URLOpenPolicy.decide(URL(string: raw)!) == .reject, "\(raw)")
        }
    }

    @Test func labelsAndMailRequireConfirmation() {
        let url = URL(string: "https://actual.example/path")!
        #expect(URLOpenPolicy.decide(url, labels: ["trusted.example"]) == .confirm(url, destination: "actual.example"))
        #expect(URLOpenPolicy.decide(url, labels: ["Read more"]) == .confirm(url, destination: "actual.example"))
        #expect(URLOpenPolicy.decide(url, labels: ["actual.example"]) == .open(url))
        #expect(URLOpenPolicy.decide(url, labels: [url.absoluteString]) == .open(url))
        #expect(URLOpenPolicy.decide(url, labels: [url.absoluteString, "Hidden"]) == .confirm(url, destination: "actual.example"))
        let mail = URL(string: "mailto:person@example.com?subject=Hello")!
        #expect(URLOpenPolicy.decide(mail) == .confirm(mail, destination: mail.absoluteString))
    }

    @Test @MainActor func environmentActionConsumesAndRoutesWithoutFallback() {
        let state = RoutingState()
        let router = ExternalURLRouter(confirm: { destination in
            state.destinations.append(destination)
            // Native modal loops can process another click; it must not launch or prompt.
            state.router?.open(URL(string: "https://reentrant.example")!)
            return state.approve
        }, launch: { state.launched.append($0) })
        state.router = router
        defer { state.router = nil }
        let url = URL(string: "https://actual.example")!
        let action = router.action(labels: [url: ["Hidden"]])
        var handled: [Bool] = []
        action(URL(string: "file:///tmp/test")!) { handled.append($0) }
        action(url) { handled.append($0) }
        #expect(state.launched.isEmpty)
        state.approve = true
        action(url) { handled.append($0) }
        #expect(state.launched == [url])
        #expect(state.destinations == ["actual.example", "actual.example"])
        #expect(handled == [true, true, true])
        let mail = URL(string: "mailto:person@example.com")!
        router.action()(mail)
        #expect(state.launched == [url, mail])
        #expect(state.destinations.last == mail.absoluteString)
        let direct = URL(string: "https://unmasked.example")!
        router.action()(direct)
        #expect(state.launched == [url, mail, direct])
    }

    @Test @MainActor func markdownKeepsDestinationWhenLabelLooksLikeURL() {
        let rich = MessageContentRenderer.rich("[https://trusted.example](https://actual.example)", [], [], .monochrome)
        let links = rich.parts.flatMap { part in part.runs.compactMap { $0.link } }
        let target = URL(string: "https://actual.example")!
        #expect(links == [target])
        #expect(URLOpenPolicy.decide(target, labels: rich.linkLabels[target] ?? []) == .confirm(target, destination: "actual.example"))
    }
}

@Suite struct InAppDiscordLinkTests {
    @MainActor private final class Recorder {
        var launched: [URL] = []
        var followed: [DeepLink] = []
    }

    @Test @MainActor func discordLinksFollowInAppAndOthersStayExternal() {
        let recorder = Recorder()
        let router = ExternalURLRouter(confirm: { _ in true }, launch: { recorder.launched.append($0) })
        let inApp: @MainActor (DeepLink) -> Void = { recorder.followed.append($0) }
        router.open(URL(string: "https://discord.com/channels/1/2/3")!, inApp: inApp)
        router.open(URL(string: "https://discord.gg/abc")!, inApp: inApp)
        router.open(URL(string: "https://example.com/page")!, inApp: inApp)
        #expect(recorder.followed == [.channel(guild: 1, channel: 2, message: 3), .invite(code: "abc")])
        #expect(recorder.launched == [URL(string: "https://example.com/page")!])
    }

    @Test @MainActor func withoutAnInAppHandlerDiscordLinksOpenExternally() {
        let recorder = Recorder()
        let router = ExternalURLRouter(confirm: { _ in true }, launch: { recorder.launched.append($0) })
        let url = URL(string: "https://discord.com/channels/1/2/3")!
        router.open(url, inApp: nil)
        #expect(recorder.launched == [url])
    }

    @Test @MainActor func environmentActionFollowsDiscordLinks() {
        let recorder = Recorder()
        let router = ExternalURLRouter(confirm: { _ in true }, launch: { recorder.launched.append($0) })
        let action = router.action(inApp: { recorder.followed.append($0) })
        var handled: [Bool] = []
        action(URL(string: "https://discord.com/channels/@me/5")!) { handled.append($0) }
        #expect(recorder.followed == [.directMessageChannel(channel: 5, message: nil)])
        #expect(recorder.launched.isEmpty)
    }
}
