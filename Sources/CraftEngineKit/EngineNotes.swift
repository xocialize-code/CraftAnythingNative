import Foundation

/// What the engine said during one stretch of a build, from a conversation's `Work` item.
public struct EngineNotes: Hashable, Sendable {
    /// What the person should read: a limit, a choice made for them, a warning.
    public var messages: [String] = []
    /// What it was doing at the time ("Asking Claude Code…"), which the engine ends with "…".
    public var progress: [String] = []

    public init(_ notes: [String]) {
        for note in notes {
            if note.hasSuffix("…") { progress.append(note) } else { messages.append(note) }
        }
    }
}
