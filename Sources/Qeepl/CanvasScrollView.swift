import AppKit

final class CanvasScrollView: NSScrollView {
    weak var canvasController: CanvasViewController?

    override func scrollWheel(with event: NSEvent) {
        canvasController?.userMovedCamera()
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        canvasController?.userMovedCamera()
        super.magnify(with: event)
    }

    override func smartMagnify(with event: NSEvent) {
        canvasController?.handleSmartMagnify(event)
    }
}
