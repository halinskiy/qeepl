import AppKit
import QuartzCore

enum NotificationMotion {
    static let key = "notice-visibility"
    static let entrance: TimeInterval = 0.32
    static let exit: TimeInterval = 0.16
    static let stagger: TimeInterval = 0.028
    static let maximumDelay: TimeInterval = 0.18
    static let reducedDuration: TimeInterval = 0.12
}

extension NotificationCardView {
    /// Animate the composited card, not its frame or text layout. Reversing
    /// starts from the current presentation, even halfway through a fade.
    func animateNoticeVisibility(_ visible: Bool, fromHidden: Bool = false,
                                 delay: TimeInterval = 0, at time: CFTimeInterval,
                                 reducedMotion: Bool) {
        guard let layer else { return }
        let presentation = layer.presentation()
        let fromOpacity: Float = fromHidden ? 0 : (presentation?.opacity ?? layer.opacity)
        let fromX: CGFloat = fromHidden ? -12 : (presentation?.transform.m41 ?? layer.transform.m41)
        let targetOpacity: Float = visible ? 1 : 0
        let targetX: CGFloat = visible || reducedMotion ? 0 : -6
        let duration = reducedMotion ? NotificationMotion.reducedDuration
            : (visible ? NotificationMotion.entrance : NotificationMotion.exit)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        alphaValue = CGFloat(targetOpacity)
        layer.transform = CATransform3DMakeTranslation(targetX, 0, 0)

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = fromOpacity
        opacity.toValue = targetOpacity
        opacity.duration = duration
        var animations: [CAAnimation] = [opacity]
        if !reducedMotion {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = fromX
            slide.toValue = targetX
            slide.duration = duration
            animations.append(slide)
        }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.beginTime = layer.convertTime(time, from: nil) + delay
        group.fillMode = .backwards
        group.timingFunction = visible
            ? CAMediaTimingFunction(controlPoints: 0.18, 0.85, 0.28, 1)
            : CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
        layer.add(group, forKey: NotificationMotion.key)
        CATransaction.commit()
    }

    func finishNoticeAnimation() {
        guard let layer, layer.animation(forKey: NotificationMotion.key) != nil
            || alphaValue != 1 || !CATransform3DIsIdentity(layer.transform) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: NotificationMotion.key)
        alphaValue = 1
        layer.transform = CATransform3DIdentity
        CATransaction.commit()
    }
}
