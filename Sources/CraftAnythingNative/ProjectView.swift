import AppKit
import CraftEngineKit
import SwiftUI

/// One project: where its build stands, what it's asking, its latest picture and its conversation.
struct ProjectView: View {
    @Environment(EngineModel.self) private var engine
    @Environment(BrowserModel.self) private var browser
    @State private var model: ProjectModel
    @State private var message = ""
    @State private var busy = false
    /// What the right panel shows: the project's details, or the window's browser.
    @State private var panel = Panel.details
    @State private var shareNote = ""
    @State private var sharing = false
    /// When the build that's running now started, as this screen saw it.
    @State private var runStarted: Date?

    init(folder: String) {
        _model = State(initialValue: ProjectModel(folder: folder))
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                header
                Divider()
                conversation
                Divider()
                composer
            }
            .frame(minWidth: 420)
            VStack(spacing: 0) {
                Picker("Show", selection: $panel) {
                    ForEach(Panel.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(8)
                .accessibilityIdentifier("projectPanel")
                Divider()
                switch panel {
                case .details: side
                case .browser: browserPane
                }
            }
            .frame(minWidth: 280, idealWidth: 360)
        }
        .navigationTitle(model.name.isEmpty ? "Project" : model.name)
        .toolbar {
            ToolbarItemGroup {
                Button("Play", systemImage: "play.fill") {
                    act {
                        if let site = await model.play(engine: engine) {
                            browser.open(site)
                            panel = .browser
                        }
                    }
                }
                    .help("Start the app or game it built, or show the website it built in the panel's browser")
                    .accessibilityIdentifier("play")
                Button("Stop Build", systemImage: "stop.fill") { act { await model.stop(engine: engine) } }
                    .disabled(!model.running && model.queued == nil)
                    .accessibilityIdentifier("stopBuild")
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.folder)])
                }
            }
        }
        .task { await model.follow(engine) }
        // Something asked for this project's browser (a website original, a page a builder opened).
        .onChange(of: browser.panelRequest, initial: true) {
            if browser.panelRequest == model.folder {
                panel = .browser
                browser.panelRequest = nil
            }
        }
        // A build that just finished, of a website: put the result in front of the person.
        .onChange(of: model.running) { was, now in
            if now && !was { runStarted = .now }
            guard was && !now else { return }
            // A page the builder showed during this build stays; it's what it wants the person to see.
            // (A build already running when this screen opened counts from half an hour back.)
            let started = runStarted ?? .now.addingTimeInterval(-30 * 60)
            if let shown = browser.builderShowedAt, shown >= started { return }
            Task {
                if let site = await model.preview(engine: engine) {
                    browser.present(site)
                    panel = .browser
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if model.running { ProgressView().controlSize(.small) }
                    Text(model.statusLabel.isEmpty ? "…" : model.statusLabel).font(.headline).accessibilityIdentifier("projectStatus")
                    if let q = model.queued { Text("Queued (\(q))").foregroundStyle(.secondary) }
                    if !model.stack.isEmpty { Text(model.stack).font(.caption).padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: Capsule()) }
                    if !model.browser.isEmpty {
                        Label(model.browser, systemImage: "safari").font(.caption).padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: Capsule())
                            .help("The browser that pictured the original. Its checks picture the build with the same one.")
                    }
                }
                if !model.note.isEmpty { Text(model.note).foregroundStyle(.secondary).textSelection(.enabled) }
                if let e = model.lastError { Text(e).foregroundStyle(.red).textSelection(.enabled) }
                if let e = engine.assetProblems[model.folder] { Text(e).foregroundStyle(.red).textSelection(.enabled).accessibilityIdentifier("assetProblem") }
                if model.refusedForCleanRoom && engine.cleanRoom { DeepModeNeeded() }
            }
            Spacer()
        }
        .padding(12)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.conversation) { item in
                        ConversationRow(item: item, waiting: model.questions).id(item.id)
                    }
                }
                .padding(12)
            }
            .onChange(of: model.conversation.count) {
                if let last = model.conversation.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        HStack {
            TextField(model.running ? "Tell the builder something…" : "Ask for a change…", text: $message, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .onSubmit(send)
                .accessibilityIdentifier("message")
            Button(model.running ? "Send" : "Start Change", action: send)
                .accessibilityIdentifier("sendMessage")
                .disabled(busy || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(12)
    }

    /// The browser, and a note to send the builder with the page it shows.
    private var browserPane: some View {
        VStack(spacing: 0) {
            BrowserBar(picks: true)
            Divider()
            BrowserPage(empty: "Type an address above, or press Play to see the website this project built. You can then send the builder the page you're on, with a note.")
            if !browser.picks.isEmpty { PickList() }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("What should the builder see here?", text: $shareNote, prompt: Text("Make the header look like this"), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...3)
                        .onSubmit(sharePage)
                        .accessibilityLabel("What should the builder see here?")
                        .accessibilityIdentifier("shareNote")
                    if sharing { ProgressView().controlSize(.small) }
                    Button("Send Page to Builder", action: sharePage)
                        .disabled(sharing || busy || browser.url == nil)
                        .accessibilityIdentifier("sharePage")
                }
                Text((model.running
                     ? "The builder gets the page's address, a picture of what you see and its text, with your note"
                     : "Starts a change with the page's address, a picture of what you see and its text, and your note")
                     + (browser.picks.isEmpty ? ". Pick (in the bar) points at parts of the page." : ", and what you picked."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }

    private func sharePage() {
        guard !sharing else { return }
        let words = shareNote.trimmingCharacters(in: .whitespacesAndNewlines)
        sharing = true
        Task {
            switch await browser.sharePage(into: model.folder) {
            case .success(let page):
                shareNote = ""
                browser.setPicking(false)
                browser.clearPicks()
                await model.send(page.message(words), engine: engine)
            case .failure(let e):
                model.lastError = e.message
            }
            sharing = false
            await engine.refreshProjects()
        }
    }

    private var side: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !model.questions.isEmpty {
                    GroupBox("Waiting for you") {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(model.questions) { q in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(q.title).font(.callout.bold())
                                    if !q.detail.isEmpty { Text(q.detail).font(.caption).foregroundStyle(.secondary) }
                                    if q.kind == .approval {
                                        HStack {
                                            Button("Deny") { act { await model.answer(q, .deny, engine: engine) } }
                                            Button("Allow") { act { await model.answer(q, .approve(), engine: engine) } }
                                        }
                                    } else {
                                        QuestionAnswerControls(request: q) { a in act { await model.answer(q, a, engine: engine) } }
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let shot = model.screenshot, let image = NSImage(contentsOf: shot) {
                    GroupBox("Latest picture") {
                        Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
                if !model.checks.isEmpty {
                    GroupBox("Checks") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(model.checks.suffix(8).enumerated()), id: \.offset) { _, c in
                                HStack(alignment: .top) {
                                    Image(systemName: c.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .foregroundStyle(c.passed ? .green : .red)
                                    VStack(alignment: .leading) {
                                        Text("\(c.check) · round \(c.round)").font(.caption.bold())
                                        Text(c.note).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let limits = model.limits {
                    GroupBox("Build limits") {
                        VStack(alignment: .leading, spacing: 6) {
                            LabeledContent("Spending", value: limits.spendingWords).accessibilityIdentifier("spendingLimit")
                            LabeledContent("Longest command", value: limits.commandWords).accessibilityIdentifier("commandLimit")
                            Text("Spending counts only builds billed to an API key. This app can't change these limits yet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Link("How to change them", destination: URL(string: "https://github.com/xocialize-code/CraftAnythingNative/releases/tag/v0.11.0")!)
                                .font(.caption)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !model.request.isEmpty {
                    GroupBox("Asked for") { Text(model.request).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                }
            }
            .padding(12)
        }
    }

    private func send() {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        message = ""
        act { await model.send(text, engine: engine) }
    }

    private func act(_ work: @escaping () async -> Void) {
        busy = true
        Task {
            await work()
            busy = false
            await engine.refreshProjects()
        }
    }
}

private struct ConversationRow: View {
    let item: ConversationItem
    /// What still waits for an answer.
    let waiting: [InboxRequest]

    var body: some View {
        switch item.kind {
        case .person(let text):
            HStack {
                Spacer(minLength: 60)
                Text(text)
                    .padding(10)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                    .textSelection(.enabled)
            }
        case .builder(let text):
            Text(BuilderText.formatted(text))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        case .step(let text):
            Label(text, systemImage: "arrow.turn.down.right")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .work(let notes, let tools):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(notes.messages.enumerated()), id: \.offset) { _, note in
                    Label(note, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("engineNote")
                }
                if !tools.isEmpty {
                    WorkRow(progress: notes.progress, tools: tools)
                } else if let last = notes.progress.last {
                    Text(last).font(.caption).foregroundStyle(.secondary)
                }
            }
        case .check(let c):
            Label("\(c.check): \(c.note)", systemImage: c.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(c.passed ? Color.secondary : Color.red)
        case .failure(let message, let remedy, let log):
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(message)
                    if let remedy { Text(remedy).font(.caption).foregroundStyle(.secondary) }
                    if let log {
                        // Shown, never opened: the builder can write to the project's folder.
                        Button("Show Log in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: log)]) }
                            .controlSize(.small)
                    }
                }
                .textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityLabel("Error")
            }
            .accessibilityIdentifier("failure")
        case .asked(let request, let answer):
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.title).bold()
                    if !request.detail.isEmpty { Text(request.detail).font(.caption).foregroundStyle(.secondary) }
                    Text(answer.map { "Answer: \($0)" } ?? (waiting.contains { $0.id == request.id } ? "Waiting for your answer" : "Not answered"))
                        .font(.caption)
                }
                .textSelection(.enabled)
            } icon: {
                Image(systemName: request.kind == .approval ? "checkmark.shield" : "questionmark.circle")
                    .accessibilityLabel(request.kind == .approval ? "Approval" : "Question")
            }
            .accessibilityIdentifier("asked")
        case .plan(let steps):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in PlanStepRow(step: step) }
            }
        case .paused:
            Label("Paused", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
        case .other(let kind, let text):
            Text([kind, text].filter { !$0.isEmpty }.joined(separator: ": "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(4)
        }
    }
}

/// A step of the builder's checklist: its state is in the icon, and in words for VoiceOver.
private struct PlanStepRow: View {
    let step: ConversationItem.PlanStep

    var body: some View {
        let (icon, state) = switch step.status {
        case .todo: ("circle", "To do")
        case .doing: ("circle.dotted", "In progress")
        case .done: ("checkmark.circle", "Done")
        case .stopped: ("stop.circle", "Stopped")
        }
        Label { Text(step.text) } icon: { Image(systemName: icon).accessibilityLabel(state) }
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(state)
    }
}

/// What the person picked on the page, each with a comment for the builder.
private struct PickList: View {
    @Environment(BrowserModel.self) private var browser

    var body: some View {
        @Bindable var browser = browser
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack {
                Text("Picked").font(.caption.bold())
                Spacer()
                Button("Clear") { browser.clearPicks() }.buttonStyle(.borderless).font(.caption).accessibilityIdentifier("clearPicks")
            }
            .padding(.horizontal, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach($browser.picks) { $pick in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(pick.id)")
                                .font(.caption.bold())
                                .frame(minWidth: 18)
                                .background(Color.orange, in: Capsule())
                                .foregroundStyle(.black)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pick.label).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                                TextField("What about it?", text: $pick.comment, prompt: Text("Make this bigger"))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.callout)
                                    .accessibilityLabel("What about pick \(pick.id)?")
                                    .accessibilityIdentifier("pickComment")
                            }
                            Button("Remove", systemImage: "xmark") { browser.removePick(pick.id) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(maxHeight: 150)
        }
        .padding(.bottom, 6)
    }
}

/// The views the project's right panel swaps between.
private enum Panel: String, CaseIterable, Identifiable {
    case details = "Details"
    case browser = "Browser"
    var id: String { rawValue }
}

/// The tool calls of one stretch of the builder's work, folded to a line.
private struct WorkRow: View {
    let progress: [String]
    let tools: [ConversationItem.ToolUse]
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(progress.enumerated()), id: \.offset) { _, p in Text(p).font(.caption) }
                ForEach(Array(tools.enumerated()), id: \.offset) { _, t in
                    Label(t.name, systemImage: t.ok ? "checkmark" : "xmark")
                        .font(.caption.monospaced())
                        .foregroundStyle(t.ok ? Color.secondary : Color.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            let failed = tools.filter { !$0.ok }.count
            Text("\(tools.count) step\(tools.count == 1 ? "" : "s")\(failed > 0 ? " · \(failed) failed" : "")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
