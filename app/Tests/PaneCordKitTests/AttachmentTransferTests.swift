import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// Redirect only the network destination. Both request construction and body progress pass
/// through the production Rust bridge and URLSession transport.
private final class LoopbackUploadHTTP: HttpTransport {
    let port: Int
    let native = URLSessionHttpTransport()
    init(port: Int) { self.port = port }
    func send(request: HttpRequest) async throws -> HttpResponse {
        var request = request
        let storage = request.method == "PUT"
        let multipart = request.headers.contains { $0.name == "Content-Type" && $0.value.hasPrefix("multipart/form-data") }
        guard var url = URLComponents(string: request.url), url.scheme == "https",
              url.host == (storage ? "discord-attachments-uploads-prd.storage.googleapis.com" : "discord.com"),
              (request.uploadProgress != nil) == (storage || multipart)
        else { throw TransportError.Network(message: "Unexpected upload destination or progress observer") }
        url.scheme = "http"
        url.host = "127.0.0.1"
        url.port = port
        request.url = try #require(url.string)
        return try await native.send(request: request)
    }
}

private final class OfflineUploadWS: WsTransport {
    func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle {
        throw TransportError.Cancelled
    }
}

private let uploadServer = #"""
import http.server, json, pathlib, socket, sys, time
directory = pathlib.Path(sys.argv[1])
mode = sys.argv[2]
class Receiver(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def receive(self):
        length = int(self.headers["Content-Length"])
        data = bytearray()
        while len(data) < length:
            chunk = self.rfile.read(min(65536, length - len(data)))
            if not chunk: raise EOFError()
            data.extend(chunk)
            if len(data) == 65536 and length > 1024*1024:
                if not self.wait_for("advance"): raise TimeoutError("no intermediate progress")
            time.sleep(.003)
        return data
    def answer(self, body):
        data = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def wait_for(self, marker):
        for _ in range(1500):
            if (directory / marker).exists(): return True
            time.sleep(.02)
        return False
    def do_PUT(self):
        assert self.headers.get("Authorization") is None
        assert self.headers["Content-Type"] == "application/octet-stream"
        index = 0 if self.path == "/part/0?signature=a%2Bb" else 1
        assert self.path == f"/part/{index}?signature=a%2Bb"
        data = self.receive()
        size = (8*1024*1024+1, 1024*1024)[index]
        assert data == bytes([65+index]) * size
        (directory / f"part{index}").touch()
        if mode in ["cancel", "logout"] and index == 0:
            if not self.wait_for("release"): return self.send_error(504)
        self.answer({})
    def do_POST(self):
        assert self.headers["Authorization"] == "loopback-fixture"
        data = self.receive()
        if self.path == "/api/v9/channels/3/attachments":
            files = json.loads(data)["files"]
            assert [f["file_size"] for f in files] == [8*1024*1024+1, 1024*1024]
            return self.answer({"attachments":[{"id":f["id"], "upload_filename":"stored/"+f["filename"],
                "upload_url":"https://discord-attachments-uploads-prd.storage.googleapis.com/part/"+f["id"]+"?signature=a%2Bb"} for f in reversed(files)]})
        assert self.path == "/api/v9/channels/3/messages"
        if self.headers["Content-Type"].startswith("multipart/form-data"):
            assert b"A"*(7*1024*1024) in data and b'filename="a.bin"' in data
            if not (directory / "limited").exists():
                (directory / "limited").touch()
                self.send_response(429)
                self.send_header("Content-Type","application/json")
                self.end_headers()
                self.wfile.write(b'{"retry_after":0.05}')
                return
        else:
            assert all((directory / f"part{i}").exists() for i in [0,1])
            assert [f["uploaded_filename"] for f in json.loads(data)["attachments"]] == ["stored/a.bin","stored/b.bin"]
        (directory / "length").write_text(str(len(data)))
        (directory / "length").rename(directory / "received")
        if not self.wait_for("release"): return self.send_error(504)
        self.answer({"id":"100", "channel_id":"3", "content":"confirmed", "author":{"id":"1","username":"fixture"},
                     "timestamp":"2026-01-01T00:00:00Z"})
class LoopbackServer(http.server.ThreadingHTTPServer):
    def server_bind(self):
        self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 128*1024)
        super().server_bind()
server = LoopbackServer(("127.0.0.1", 0), Receiver)
print(server.server_port, flush=True)
server.serve_forever()
"""#

private enum TransferCase: String, CaseIterable, Sendable { case multipart, staged, cancel, logout }

@MainActor @Test(arguments: TransferCase.allCases)
private func composerReportsBytesBeforeHTTPConfirmation(mode: TransferCase) async throws {
    let staged = mode != .multipart
    let interrupt = mode == .cancel || mode == .logout
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let server = Process()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    server.arguments = ["-u", "-c", uploadServer, directory.path, mode.rawValue]
    let output = Pipe()
    server.standardOutput = output
    try server.run()
    defer { if server.isRunning { server.terminate() }; server.waitUntilExit() }
    let portText = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    let port = try #require(Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)))
    let client = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: LoopbackUploadHTTP(port: port), ws: OfflineUploadWS())
    try client.start(token: "loopback-fixture")
    let timeline = ChannelTimeline(channelID: 3, service: CoreDiscordClient(client: client), uploadBudget: UploadRetentionBudget(limit: 16 * 1024 * 1024))
    var files = [MessageUpload(filename: "a.bin", data: Data(repeating: 65, count: staged ? 8 * 1024 * 1024 + 1 : 7 * 1024 * 1024))]
    if staged { files.append(MessageUpload(filename: "b.bin", data: Data(repeating: 66, count: 1024 * 1024))) }
    let sending = Task { await timeline.send("caption", author: User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0), files: files) }
    let received = directory.appendingPathComponent(interrupt ? "part0" : "received")
    let deadline = ContinuousClock.now + .seconds(30)
    var sawIntermediate = false
    while ContinuousClock.now < deadline {
        if let counts = timeline.messages.first?.uploadProgress?.counts {
            if !sawIntermediate, 0 < counts.sent, counts.sent < counts.total {
                sawIntermediate = true
                try Data().write(to: directory.appendingPathComponent("advance"))
            }
            if (interrupt || counts.sent == counts.total) && FileManager.default.fileExists(atPath: received.path) { break }
        }
        if timeline.messages.first?.delivery == .failed { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(sawIntermediate)
    #expect(timeline.messages.first?.delivery == .sending)
    if interrupt {
        #expect(FileManager.default.fileExists(atPath: received.path))
        if mode == .logout {
            timeline.discardUploadPayloads()
            client.cancelRequests()
        } else {
            sending.cancel()
        }
        let started = ContinuousClock.now
        #expect(!(await sending.value))
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(timeline.messages.first?.delivery == .failed)
        #expect(timeline.messages.first?.uploadProgress == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("part1").path))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("received").path))
        await client.shutdown(logout: false)
        return
    }
    let counts = timeline.messages.first?.uploadProgress?.counts
    let wireLength = try? String(contentsOf: received, encoding: .utf8)
    let expected = staged ? UInt64(files.reduce(0) { $0 + $1.data.count }) : wireLength.flatMap(UInt64.init)
    #expect(expected != nil && counts?.sent == expected && counts?.total == expected)
    try Data().write(to: directory.appendingPathComponent("release"))
    #expect(await sending.value)
    #expect(timeline.messages.first?.id == 100)
    #expect(timeline.messages.first?.uploadProgress == nil)
    await client.shutdown(logout: false)
}
