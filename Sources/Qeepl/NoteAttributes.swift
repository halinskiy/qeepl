import AppKit

/// The attributes NotePane styles a note with and NoteLayoutManager draws.
extension NSAttributedString.Key {
    static let noteCheckbox = NSAttributedString.Key("QeeplNoteCheckbox")
    /// Comment field block number (0.4.99).
    static let noteComment = NSAttributedString.Key("QeeplNoteComment")
    /// An empty one-line field: draws the placeholder.
    static let noteCommentEmpty = NSAttributedString.Key("QeeplNoteCommentEmpty")
    /// The archive's title row; the value is how many tasks it holds.
    static let noteArchiveHeader = NSAttributedString.Key("QeeplNoteArchiveHeader")
    /// Which section a row is (its lowercased title, 0.4.132).
    static let noteFoldKey = NSAttributedString.Key("QeeplNoteFoldKey")
    /// A task line whose conversation or taken poll is a badge at its right
    /// end (0.4.185): a `NoteBadge`.
    static let noteTaskBadge = NSAttributedString.Key("QeeplNoteTaskBadge")
    /// Lines of a field with only the person's words (no agent): a quiet line
    /// under the task, no box (0.4.185). The value is the task's key.
    static let noteInlineField = NSAttributedString.Key("QeeplNoteInlineField")
    /// An empty such field: no height until the pointer rests on its task or
    /// the caret is in it, then it opens smoothly. The value is the task's key.
    static let noteQuietField = NSAttributedString.Key("QeeplNoteQuietField")
    /// The first line of a poll's field while it waits for the person.
    static let notePollPending = NSAttributedString.Key("QeeplNotePollPending")
    /// Text of a collapsed archive: takes no room, never holds the caret.
    static let noteHidden = NSAttributedString.Key("QeeplNoteHidden")
    /// The agent's own notes block number; the title line carries the
    /// frame's title (0.4.105).
    static let noteService = NSAttributedString.Key("QeeplNoteService")
    static let noteServiceLabel = NSAttributedString.Key("QeeplNoteServiceLabel")
    /// A file path that exists on this Mac: the path as written (0.4.105).
    static let notePath = NSAttributedString.Key("QeeplNotePath")
    /// The task in work with an estimate: its key; a bar is drawn under it (0.4.164).
    static let noteEstimate = NSAttributedString.Key("QeeplNoteEstimate")
    /// An answer option line: bit 1 chosen, bit 2 recommended (0.4.116).
    static let noteOption = NSAttributedString.Key("QeeplNoteOption")
    /// A section heading: how many tasks are under it (0.4.122).
    static let noteSectionCount = NSAttributedString.Key("QeeplNoteSectionCount")
}

/// What a task's badge says (0.4.185): a taken poll's answer with a tick, or
/// a conversation's number of turns with a speech bubble. A click opens the
/// field under the task, another folds it.
final class NoteBadge: NSObject {
    enum Kind { case poll, thread }
    let kind: Kind
    let text: String
    let open: Bool

    init(kind: Kind, text: String, open: Bool) {
        self.kind = kind
        self.text = text
        self.open = open
    }

    static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    static let height: CGFloat = 22
    static let iconWidth: CGFloat = 13
    /// Between the badge and the task text, and the badge's own padding.
    static let gap: CGFloat = 12
    static let pad: CGFloat = 9
    /// Open, the words cover the task text: a whole answer fits (was 24 while
    /// the open badge sat beside the text).
    static let maxText = 64

    /// The words drawn: a long answer ends in an ellipsis.
    var shown: String { text.count > Self.maxText ? String(text.prefix(Self.maxText - 1)) + "\u{2026}" : text }

    var width: CGFloat {
        ceil((shown as NSString).size(withAttributes: [.font: Self.font]).width) + Self.iconWidth + 5 + 2 * Self.pad
    }

    /// Folded to a circle with its sign at the task's right (like
    /// the header chips): the words come out leftwards under the pointer.
    static let collapsed: CGFloat = height

    /// The width `p` of the way from the circle to the whole badge.
    func width(open p: CGFloat) -> CGFloat {
        let p = max(0, min(1, p))
        return Self.collapsed + (width - Self.collapsed) * p
    }
}
