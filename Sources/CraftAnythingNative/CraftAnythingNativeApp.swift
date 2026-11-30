import AppKit
import CraftEngineKit
import SwiftUI

/// How this run was started: normally, as a check that saves a picture of the window and quits
/// (`--screenshot <file>`), or as a check that stays open on a folder of its own
/// (`--check` for a fresh temporary one, `--check-folder <folder>` for one that is kept; both are
/// for driving the app with AppProbe).
struct LaunchOptions {
    var screenshot: URL?
    /// Where a check keeps the engine's settings, projects and inbox, away from the person's own.
    var checkFolder: URL?
    /// A check that stays open on a fresh temporary folder (`--check`).
    var check = false
    var section: SidebarItem = .newBuild

    static func parse(_ args: [String]) -> LaunchOptions {
        var o = LaunchOptions()
        var it = args.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--screenshot": o.screenshot = it.next().map { URL(fileURLWithPath: $0) }
            case "--check-folder": o.checkFolder = it.next().map { URL(fileURLWithPath: $0, isDirectory: true) }
            case "--check": o.check = true
            case "--section":
                switch it.next() {
                case "tools": o.section = .tools
                case "browser": o.section = .browser
                case let p? where p.hasPrefix("/"): o.section = .project(p)
                default: o.section = .newBuild
                }
            default: break
            }
        }
        return o
    }
}

/// Quitting stops the engine first: a call it's still in (a check waiting for a build) would
/// otherwise keep it running after the app is gone.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var engine: EngineModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let engine else { return .terminateNow }
        Task { @MainActor in
            await engine.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct CraftAnythingNativeApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var engine: EngineModel
    private let options = LaunchOptions.parse(CommandLine.arguments)

    init() {
        let options = LaunchOptions.parse(CommandLine.arguments)
        let fm = FileManager.default
        if options.screenshot != nil || options.checkFolder != nil || options.check {
            // A check, not the person using the app: the engine's settings, projects and inbox go
            // to the folder the check names, or to a fresh temp folder.
            let temp = options.checkFolder ?? fm.temporaryDirectory.appendingPathComponent("CraftAnythingNative-check-\(UUID().uuidString)")
            let config = temp.appendingPathComponent("config")
            Self.keepProjects(in: temp.appendingPathComponent("projects"), config: config)
            // A check's own socket, short enough for one (a temp folder's path can be too long).
            let socket = "/tmp/craft-anything-browser-\(getpid()).sock"
            _engine = State(initialValue: EngineModel(inboxDir: temp.appendingPathComponent("inbox"), configDir: config, browserSocket: socket))
        } else {
            let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
            _engine = State(initialValue: EngineModel(inboxDir: support.appendingPathComponent("CraftAnythingNative/inbox")))
        }
        BrowserRegistry.shared.listen(at: engine.browserSocket)
        // Run straight from .build (not a bundled .app), the window and menu bar need this.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApp.activate()
    }

    /// A check's first settings: its projects are kept in `projects`. Without this the engine
    /// lists and saves in the person's own projects folder, whatever settings folder it reads.
    /// Settings a check already has are left as they are.
    private static func keepProjects(in projects: URL, config: URL) {
        let fm = FileManager.default
        let file = config.appendingPathComponent("config.toml")
        guard !fm.fileExists(atPath: file.path) else { return }
        try? fm.createDirectory(at: config, withIntermediateDirectories: true)
        try? fm.createDirectory(at: projects, withIntermediateDirectories: true)
        let path = projects.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        try? Data("projects_dir = \"\(path)\"\n".utf8).write(to: file)
    }

    var body: some Scene {
        // A short id: it becomes the window's accessibility identifier ("main-AppWindow-1").
        WindowGroup("Craft Anything", id: "main") {
            ContentView(initial: options.section)
                .environment(engine)
                .frame(minWidth: 900, minHeight: 600)
                .task {
                    delegate.engine = engine
                    BrowserRegistry.shared.engine = engine
                    await engine.start()
                    if let file = options.screenshot { await Screenshot.saveAndQuit(to: file, engine: engine) }
                }
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Restart Engine") { Task { await engine.start() } }
            }
        }

        Settings {
            SettingsView().environment(engine)
        }
    }
}

/// Saves the window to a PNG without asking for screen recording, then quits.
enum Screenshot {
    @MainActor
    static func saveAndQuit(to file: URL, engine: EngineModel) async {
        // Let the window draw what the engine loaded.
        try? await Task.sleep(for: .seconds(2))
        guard let window = NSApp.windows.first(where: { $0.isVisible }), let view = window.contentView?.superview,
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            FileHandle.standardError.write(Data("No window to save.\n".utf8))
            exit(1)
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: file)) != nil else {
            FileHandle.standardError.write(Data("Couldn't save \(file.path).\n".utf8))
            exit(1)
        }
        await engine.stop()
        exit(0)
    }
}
