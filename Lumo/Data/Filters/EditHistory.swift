import Foundation

/// Undo/redo stacks of committed edit states (filter changes, slider releases). At most `maxDepth` undo steps.
struct EditHistory: Equatable, Sendable {
    static let maxDepth = 30

    private(set) var undoStack: [EditState] = []
    private(set) var redoStack: [EditState] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Records the state that was current before a new commit; clears redo.
    mutating func record(_ previous: EditState) {
        undoStack.append(previous)
        if undoStack.count > Self.maxDepth { undoStack.removeFirst(undoStack.count - Self.maxDepth) }
        redoStack.removeAll()
    }

    /// The state to go back to (nil when there is none); `current` becomes redoable.
    mutating func undo(from current: EditState) -> EditState? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return previous
    }

    /// The state to go forward to (nil when there is none); `current` becomes undoable.
    mutating func redo(from current: EditState) -> EditState? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }
}
