import AppKit

extension CanvasViewController {
    /// A spinner left in a restored note has ended when its agent was this
    /// Mac's and its shell did not outlive the restart (0.4.205). Unknown
    /// owners are left alone, except on the first launch that keeps owners
    /// at all, which behaves as before (every spinner stops).
    static func spinnerEnded(note: String, task: String) -> Bool {
        guard NoteWorking.shared.knowsOwners else { return true }
        guard let owner = NoteWorking.shared.owner(note: note, task: task), owner.hasPrefix("term:") else { return false }
        return !PtyKeeper.shared.outlived(String(owner.dropFirst(5)))
    }

    /// After a restart, notes of the other Mac come back by sync: spinners
    /// this Mac's agents left there stop only if those agents are gone.
    func stopSpinnersOfGoneAgents() {
        let live = Set(canvasWindows.filter { !$0.isMirror && $0.kind == .terminal }.map(\.id))
        for terminal in NoteWorking.shared.owners where !live.contains(terminal) {
            Log.info("note", "spinners of \(terminal.prefix(8)) stop: its terminal did not come back")
            stopSpinners(of: terminal)
        }
    }
}
