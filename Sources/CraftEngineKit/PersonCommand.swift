import Foundation

/// One engine tool run by the engine's own command line, `craft-anything-cli <tool> --json -`.
///
/// Since 0.8.0 the engine takes every MCP client for an agent, and an agent can't loosen what the
/// person allows: it refuses `project_inbox_answer` for an approval, and ignores `generate_assets`.
/// Its command line counts as the person, so what the person clicks in this app goes that way.
/// Only for that: nothing a builder can reach may call it. The environment is passed on as it is,
/// `CRAFT_ANYTHING_AGENT` included, so an app that an agent started still counts as the agent.
public struct PersonCommand: Sendable {
    public var engine: URL
    /// The running engine's environment, so both use the same settings folder.
    public var environment: [String: String]

    public init(engine: URL, environment: [String: String]) {
        self.engine = engine
        self.environment = environment
    }

    /// Run a tool. The arguments go in on stdin, so what the person typed isn't in the process
    /// list. Failures to run the engine come back as an error result, like a tool's own.
    public func run(_ tool: String, _ arguments: JSONValue, timeout: Duration = .seconds(60)) async -> ToolResult {
        let arguments = Data(arguments.compact().utf8)
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: runAndWait(tool, arguments, timeout: timeout))
            }
        }
    }

    private func runAndWait(_ tool: String, _ arguments: Data, timeout: Duration) -> ToolResult {
        let process = Process()
        let (input, output, errors) = (Pipe(), Pipe(), Pipe())
        process.executableURL = engine
        process.arguments = [tool.replacingOccurrences(of: "_", with: "-"), "--json", "-"]
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // An engine that exits before reading its input is an error here, not a SIGPIPE to the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let tail = TextTail(limit: 5)
        errors.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { tail.append(d) }
        }
        do {
            try process.run()
        } catch {
            return ToolResult(failure: "Couldn't start the engine at \(engine.path): \(error.localizedDescription)")
        }
        let overdue = DispatchWorkItem { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let (seconds, attoseconds) = timeout.components
        DispatchQueue.global().asyncAfter(deadline: .now() + Double(seconds) + Double(attoseconds) / 1e18, execute: overdue)
        try? input.fileHandleForWriting.write(contentsOf: arguments)
        try? input.fileHandleForWriting.close()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        overdue.cancel()
        if process.terminationReason == .uncaughtSignal {
            return ToolResult(failure: "The engine didn't finish \(tool).")
        }
        // The engine prints one JSON document: `{"result": …}`, or `{"error": …}` and a non-zero exit.
        guard let json = JSONValue.parse(text), json["result"] != nil || json["error"] != nil else {
            return ToolResult(failure: "The engine didn't answer \(tool) (exit \(process.terminationStatus)). \(tail.text)")
        }
        return ToolResult(json: ["isError": .bool(json["error"] != nil), "content": [["type": "text", "text": .string(text)]]])
    }

    /// Let a project's builder generate pictures and 3D models, just after its first build started
    /// with them off. Returns why the builder won't make any, or nil when it can and knows it.
    ///
    /// The build is already on its way to writing the builder's instructions, which offer assets
    /// only when they're on. It re-reads the project just before that, as it clears the limits it
    /// owes a new project (`limits_to_tell`). So when those are still owed after this was saved, the
    /// instructions will have it; when they aren't, they may not, and `note` tells the builder.
    public func allowAssets(in folder: String, note: @Sendable (String) async -> ToolResult) async -> String? {
        let set = await run("project_assets_allow", ["project": .string(folder), "allow": true])
        guard set.result?["generate_assets"]?.bool == true else {
            return "Game assets couldn't be turned on for this project. \(set.errorMessage ?? "The engine left them off.")"
        }
        if Self.stillOwesLimits(folder) { return nil }
        let told = await note(Self.assetsNote)
        return told.errorMessage.map { "Game assets are on for this project, but the builder couldn't be told yet, so ask for them in your next message. \($0)" }
    }

    /// In the person's words: it shows as theirs in the project's conversation.
    static let assetsNote = "I've turned on generated assets for this game: you can make pictures with assets_image_generate and 3D models with assets_model_generate, within the project's asset budget."

    static func stillOwesLimits(_ folder: String) -> Bool {
        let file = URL(fileURLWithPath: folder).appendingPathComponent("craft.json")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        return JSONValue.parse(text)?["limits_to_tell"]?.string != nil
    }
}
