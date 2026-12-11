import AppKit

/// Steps are evaluated on the host, so rapid shortcuts do not reuse a stale
/// mirror size while its geometry reply is still in flight.
enum TerminalFontChange: Equatable {
    case size(CGFloat)
    case step(Int)

    init?(request: [String: Any]) {
        if let size = (request["size"] as? NSNumber)?.doubleValue, request["step"] == nil,
           size.isFinite, (8...72).contains(size) {
            self = .size(CGFloat(size))
        } else if let step = request["step"] as? Int, request["size"] == nil,
                  step == -1 || step == 1 {
            self = .step(step)
        } else {
            return nil
        }
    }

    var request: [String: Any] {
        switch self {
        case .size(let size): return ["size": Double(size)]
        case .step(let step): return ["step": step]
        }
    }

    func applyLocally() {
        switch self {
        case .size(let size): TerminalPane.fontSize = size
        case .step(let step): TerminalPane.stepFontSize(step)
        }
    }
}
