import Foundation

/// One line of a project's conversation, from `project_show`.
public struct ConversationItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case person(String)
        case builder(String)
        case step(String)
        /// What the engine had to say (a limit, a warning), and the tool calls the builder made.
        case work(notes: EngineNotes, tools: [ToolUse])
        case check(CheckResult)
        /// What went wrong, what to do about it, and the log with the details, when there are any.
        case failure(String, remedy: String?, log: String?)
        /// A question or an approval. No answer: it still waits, or ended without one.
        case asked(InboxRequest, answer: String?)
        case plan([PlanStep])
        case paused
        /// Something this app doesn't know yet, from a newer engine: its name and its text.
        case other(String, String)
    }

    public struct ToolUse: Hashable, Sendable {
        public var name: String
        public var ok: Bool
    }

    /// A step of the builder's own checklist.
    public struct PlanStep: Hashable, Sendable {
        /// `stopped`: the run ended with the step still open.
        public enum Status: String, Sendable { case todo = "Todo", doing = "Doing", done = "Done", stopped = "Stopped" }
        public var text: String
        public var status: Status
    }

    public var id: Int
    public var kind: Kind

    /// nil for an item that only tells an app what to hide.
    public init?(id: Int, json: JSONValue) {
        self.id = id
        if let name = json.string {
            switch name {
            case "Paused": kind = .paused
            case "PlanDismissed": return nil
            default: kind = .other(name, "")
            }
            return
        }
        guard let (name, value) = json.object?.first else {
            kind = .other("", json.compact())
            return
        }
        let text = value["text"]?.string
        switch name {
        // With pictures it's an object, whose text already says how many there are.
        case "User": kind = .person(value.string ?? text ?? "")
        case "Agent": kind = .builder(text ?? "")
        case "Step": kind = .step(text ?? "")
        case "Work":
            let tools = (value["tools"]?.array ?? []).compactMap { t -> ToolUse? in
                guard let pair = t.array, let name = pair.first?.string else { return nil }
                return ToolUse(name: name, ok: pair.dropFirst().first?.bool ?? true)
            }
            kind = .work(notes: EngineNotes(value["notes"]?.array?.compactMap(\.string) ?? []), tools: tools)
        case "Plan":
            kind = .plan((value.array ?? []).compactMap { s in
                guard let text = s["text"]?.string else { return nil }
                return PlanStep(text: text, status: s["status"]?.string.flatMap(PlanStep.Status.init) ?? .todo)
            })
        default:
            if name == "Check", let check = CheckResult(json: value) {
                kind = .check(check)
            } else if name == "Error", let message = value["message"]?.string {
                kind = .failure(message, remedy: value["remediation"]?.string, log: value["log"]?.string)
            } else if name == "Ask", let request = value["request"].flatMap(InboxRequest.init(json:)) {
                kind = .asked(request, answer: value["answer"]?.string)
            } else {
                kind = .other(name, value.string ?? text ?? value["message"]?.string ?? value.compact())
            }
        }
    }
}

/// A check's result.
public struct CheckResult: Hashable, Sendable {
    public var check: String
    public var passed: Bool
    public var note: String
    public var round: Int
    public var artifacts: [String]

    public init?(json: JSONValue?) {
        guard let json, let check = json["check"]?.string else { return nil }
        self.check = check
        passed = json["passed"]?.bool ?? false
        note = json["note"]?.string ?? ""
        round = json["round"]?.int ?? 0
        artifacts = json["artifacts"]?.array?.compactMap(\.string) ?? []
    }
}
