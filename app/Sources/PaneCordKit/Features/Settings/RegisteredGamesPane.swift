import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Registered Games: add applications as games, rename them, remove them.
struct RegisteredGamesPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var registry: RegisteredGames = .shared
    @State private var running: [Running] = []
    @State private var isImporting = false
    @State private var error: String?

    struct Running: Identifiable, Equatable {
        var path: String
        var appName: String
        /// The title detection would share, or nil when the app is not seen as a game.
        var detected: String?
        var id: String { path }
    }

    var body: some View {
        Form {
            if let games = model.localGames {
                Section {
                    Toggle(LocalizedString.string("settings.privacy.localGameDetection"),
                           isOn: Binding(get: { games.enabled }, set: { games.setEnabled($0) }))
                        .disabled(model.currentUser == nil)
                    Text(LocalizedString.string("settings.privacy.localGameNote"))
                        .font(.caption).foregroundStyle(.secondary)
                    if let error = games.error {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section(LocalizedString.string("games.registered")) {
                if registry.games.isEmpty {
                    Text(LocalizedString.string("games.none")).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(registry.games) { game in
                    RegisteredGameRow(game: game, registry: registry)
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Menu(LocalizedString.string("games.addRunning")) {
                        ForEach(addable) { app in
                            Button(app.appName) { add(path: app.path, name: app.detected ?? app.appName) }
                        }
                    }
                    .fixedSize()
                    .disabled(addable.isEmpty)
                    Button(LocalizedString.string("games.addApplication")) { isImporting = true }
                }
            }
            Section(LocalizedString.string("games.detected")) {
                if detected.isEmpty {
                    Text(LocalizedString.string("games.detectedNone")).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(detected) { app in
                    HStack(spacing: 10) {
                        GameIcon(path: app.path)
                        Text(app.detected ?? app.appName)
                        Spacer()
                        Button(LocalizedString.string("games.rename")) {
                            add(path: app.path, name: app.detected ?? app.appName, manual: false)
                        }
                        .accessibilityLabel(LocalizedString.string("games.renameName", app.detected ?? app.appName))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .animation(reduceMotion ? nil : .paneStandard, value: registry.games.map(\.path))
        .animation(reduceMotion ? nil : .paneStandard, value: running)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.application]) { result in
            guard case .success(let url) = result else { return }
            add(path: url.standardizedFileURL.path,
                name: FileManager.default.displayName(atPath: url.path)
                    .replacingOccurrences(of: ".app", with: ""))
        }
        .onAppear(perform: refresh)
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refresh() }
    }

    private var addable: [Running] { running.filter { registry.entry(path: $0.path) == nil } }
    private var detected: [Running] { addable.filter { $0.detected != nil } }

    private func add(path: String, name: String, manual: Bool = true) {
        error = registry.register(path: path, name: name, manual: manual)
            ? nil : LocalizedString.string("games.invalidName")
    }

    private func refresh() {
        let catalog = MacGameCatalog.defaultFile.flatMap(MacGameCatalog.cached(at:))
        let own = Bundle.main.bundleURL.standardizedFileURL.path
        var seen = Set<String>()
        running = NSWorkspace.shared.runningApplications.compactMap { app -> Running? in
            guard app.activationPolicy == .regular, let url = app.bundleURL else { return nil }
            let path = url.standardizedFileURL.path
            guard path != own, seen.insert(path).inserted else { return nil }
            return Running(path: path, appName: app.localizedName ?? url.deletingPathExtension().lastPathComponent,
                           detected: RunningGames.name(of: url, executable: app.executableURL,
                                                       catalog: catalog, registry: registry))
        }
        .sorted { $0.appName.localizedStandardCompare($1.appName) == .orderedAscending }
    }
}

private struct GameIcon: View {
    var path: String

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }
}

private struct RegisteredGameRow: View {
    var game: RegisteredGame
    var registry: RegisteredGames
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            GameIcon(path: game.path)
            TextField(LocalizedString.string("games.name"), text: $name)
                .labelsHidden()
                .focused($focused)
                .onSubmit(commit)
            Button {
                registry.remove(path: game.path)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless).handPointer()
            .help(LocalizedString.string("games.remove", game.name))
            .accessibilityLabel(LocalizedString.string("games.remove", game.name))
        }
        .help(game.path)
        .task(id: game.name) { name = game.name }
        .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
    }

    /// A refused name goes back to the saved one.
    private func commit() {
        if name != game.name, !registry.register(path: game.path, name: name, manual: game.manual) {
            name = game.name
        }
    }
}
