import Foundation

/// A project's build limits, from what the engine's `project_build_budget` and
/// `project_command_limit` answer when they're only asked to read.
public struct BuildLimits: Equatable, Sendable {
    /// What its builds may be billed to API keys, in US dollars; nil when there's no limit.
    public var spending: Double?
    /// What they were billed so far; nil when the engine can't tell.
    public var billed: Double?
    /// The longest one of the builder's commands may run.
    public var commandMinutes: Int
    /// The project has no command limit of its own, so the one in the engine's settings holds.
    public var commandFromSettings: Bool

    /// nil when the engine has no such limits (before 0.8.0) or can't read the project.
    public init?(budget: ToolResult, command: ToolResult) {
        guard let b = budget.result, let c = command.result, let minutes = c["in_effect_minutes"]?.int else { return nil }
        spending = b["budget_usd"]?.number
        billed = b["api_billed_usd"]?.number
        commandMinutes = minutes
        commandFromSettings = c["minutes"]?.int == nil
    }

    public var spendingWords: String {
        let limit = spending.map(Self.dollars) ?? "No limit"
        guard let billed, billed > 0 else { return limit }
        return "\(limit) · \(Self.dollars(billed)) billed so far"
    }

    public var commandWords: String {
        let (h, m) = commandMinutes.quotientAndRemainder(dividingBy: 60)
        let time = [h > 0 ? "\(h) h" : nil, m > 0 || h == 0 ? "\(m) min" : nil].compactMap { $0 }.joined(separator: " ")
        return commandFromSettings ? "\(time) (from Settings)" : time
    }

    /// "$10", "$0.42", and never "$0.00" for something billed.
    static func dollars(_ amount: Double) -> String {
        if amount > 0, amount < 0.01 { return "less than $0.01" }
        return amount == amount.rounded() ? String(format: "$%.0f", amount) : String(format: "$%.2f", amount)
    }
}
