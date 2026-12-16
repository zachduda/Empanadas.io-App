import SwiftUI
import UIKit

extension View {
    func slidesBetweenTabs<Tab: Hashable>(_ tabs: [Tab], selection: Binding<Tab>) -> some View {
        background(TabSlidesHook(tabs: tabs, selection: selection))
    }

    func keepsSidewaysDrags() -> some View {
        background(SidewaysDragMarker())
    }
}

private struct TabSlidesHook<Tab: Hashable>: UIViewRepresentable {
    let tabs: [Tab]
    let selection: Binding<Tab>

    func makeUIView(context: Context) -> TabSlidesHookView {
        let view = TabSlidesHookView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: TabSlidesHookView, context: Context) {
        let tabs = tabs
        let selection = selection
        view.select = { index in
            guard tabs.indices.contains(index), selection.wrappedValue != tabs[index] else { return }
            selection.wrappedValue = tabs[index]
        }
        view.attach()
    }
}

private final class TabSlidesHookView: UIView {
    var select: (@MainActor (Int) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attach()
    }

    func attach() {
        guard window != nil,
              let controller = sequence(first: self as UIResponder, next: { $0.next })
                .first(where: { $0 is UITabBarController }) as? UITabBarController
        else { return }
        TabSwipe.attach(to: controller).select = select
    }
}

private struct SidewaysDragMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> SidewaysDragMarkerView {
        let view = SidewaysDragMarkerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: SidewaysDragMarkerView, context: Context) {}
}

private final class SidewaysDragMarkerView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            TabSwipe.markers.add(self)
        } else {
            TabSwipe.markers.remove(self)
        }
    }
}

extension UITabBarController {
    var pages: [UIViewController]? {
        if let viewControllers { return viewControllers }
        if #available(iOS 18.0, *) {
            let pages = tabs.compactMap(\.viewController)
            return pages.isEmpty ? nil : pages
        }
        return nil
    }
}

@MainActor
final class TabSwipe: NSObject, UIGestureRecognizerDelegate {
    fileprivate static let markers = NSHashTable<UIView>.weakObjects()

    static func attach(to controller: UITabBarController) -> TabSwipe {
        if let swipe = controller.view.gestureRecognizers?.lazy.compactMap({ ($0 as? Pan)?.swipe }).first {
            swipe.claimDelegate()
            return swipe
        }
        return TabSwipe(controller)
    }

    var select: (@MainActor (Int) -> Void)?

    private weak var controller: UITabBarController?
    private weak var pan: Pan?
    private let transitions = Transitions()
    private var slide: Slide?
    private var isSwiping = false
    private var interaction: SwipeInteraction?

    private var origin: Int?

    private var isRestoring = false

    private init(_ controller: UITabBarController) {
        self.controller = controller
        super.init()
        transitions.swipe = self
        claimDelegate()
        let pan = Pan(target: self, action: #selector(swiped(_:)))
        pan.swipe = self
        pan.delegate = self
        pan.isEnabled = !ProcessInfo.processInfo.isiOSAppOnMac
        controller.view.addGestureRecognizer(pan)
        self.pan = pan
    }

    private func claimDelegate() {
        guard let controller, controller.delegate !== transitions else { return }
        transitions.forward = controller.delegate
        controller.delegate = transitions
    }

    fileprivate func animator(from: UIViewController, to: UIViewController) -> Slide? {
        guard !isRestoring, let controller, let tabs = controller.pages,
              let start = tabs.firstIndex(of: from), let end = tabs.firstIndex(of: to), start != end
        else { return nil }
        let slide = Slide(entersFromRight: (end > start) != isRightToLeft,
                          fades: UIAccessibility.isReduceMotionEnabled)
        slide.ended = { [weak self, weak slide] completed in
            guard let self, let slide, self.slide === slide else { return }
            self.slide = nil
            self.interaction = nil
            self.restoreOrigin(ifCompleted: completed)
            if let controller = self.controller { self.select?(controller.selectedIndex) }
        }
        self.slide = slide
        return slide
    }

    private func restoreOrigin(ifCompleted completed: Bool) {
        defer { origin = nil }
        guard !completed, let controller, let origin, controller.selectedIndex != origin else { return }
        isRestoring = true
        controller.selectedIndex = origin
        isRestoring = false
    }

    fileprivate func interaction(for animator: any UIViewControllerAnimatedTransitioning)
        -> (any UIViewControllerInteractiveTransitioning)? {
        guard isSwiping, interaction == nil, let slide = animator as? Slide, slide === self.slide else { return nil }
        let interaction = SwipeInteraction(slide: slide)
        self.interaction = interaction
        return interaction
    }

    @objc private func swiped(_ pan: UIPanGestureRecognizer) {
        guard let view = controller?.view else { return }
        let width = view.bounds.width
        let x = pan.translation(in: view).x
        switch pan.state {
        case .began:
            if let target = neighbour(towards: pan.velocity(in: view).x) { begin(to: target) }
        case .changed:
            follow(x, width: width)
        case .ended, .cancelled, .failed:
            letGo(at: x, speed: pan.velocity(in: view).x, width: width, cancelled: pan.state != .ended)
        default:
            break
        }
    }

    func canBegin(towards x: CGFloat) -> Bool {
        guard let controller, controller.transitionCoordinator == nil, controller.presentedViewController == nil,
              neighbour(towards: x) != nil
        else { return false }
        return isOnFirstScreen(controller.selectedViewController)
    }

    func begin(to target: Int) {
        guard let controller else { return }
        isSwiping = true
        interaction = nil
        origin = controller.selectedIndex
        controller.selectedIndex = target
        select?(controller.selectedIndex)
    }

    func follow(_ x: CGFloat, width: CGFloat) {
        guard let interaction else { return }
        interaction.update(progress(of: interaction.slide, x, width: width))
    }

    func letGo(at x: CGFloat, speed: CGFloat, width: CGFloat, cancelled: Bool) {
        isSwiping = false
        guard let interaction else { return }
        let width = max(width, 1)
        let speed = along(interaction.slide, speed)
        let projected = progress(of: interaction.slide, x, width: width) + speed * 0.15 / width
        interaction.end(finishing: !cancelled && projected > 0.5, speed: speed, distance: width)
    }

    private var isRightToLeft: Bool {
        controller?.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
    }

    private func along(_ slide: Slide, _ x: CGFloat) -> CGFloat {
        slide.entersFromRight ? -x : x
    }

    private func progress(of slide: Slide, _ x: CGFloat, width: CGFloat) -> CGFloat {
        min(max(along(slide, x) / max(width, 1), 0), 1)
    }

    private func neighbour(towards x: CGFloat) -> Int? {
        guard let controller, let count = controller.pages?.count, x != 0 else { return nil }
        let current = controller.selectedIndex
        guard current < count else { return nil }
        let target = current + ((x < 0) != isRightToLeft ? 1 : -1)
        return (0..<count).contains(target) ? target : nil
    }

    private func isOnFirstScreen(_ tab: UIViewController?) -> Bool {
        guard let tab else { return false }
        guard let navigation = Self.navigationController(in: tab) else { return true }
        return navigation.viewControllers.count <= 1 && navigation.transitionCoordinator == nil
    }

    private static func navigationController(in controller: UIViewController) -> UINavigationController? {
        if let navigation = controller as? UINavigationController { return navigation }
        for child in controller.children {
            if let navigation = navigationController(in: child) { return navigation }
        }
        return nil
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan, recognizer === pan, let view = controller?.view else { return false }
        let velocity = pan.velocity(in: view)
        // Anything nearer up or down is a scroll.
        return abs(velocity.x) > abs(velocity.y) * 1.5 && canBegin(towards: velocity.x)
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let controller, let touched = touch.view else { return true }
        for view in sequence(first: touched, next: { $0.superview }) {
            if view === controller.view { break }
            if view === controller.tabBar || view is UIControl { return false }
            if let scrollView = view as? UIScrollView, scrollView.scrollsSideways { return false }
        }
        return !Self.markers.allObjects.contains { marker in
            marker.window === touched.window && marker.bounds.contains(touch.location(in: marker))
        }
    }
}

private final class Pan: UIPanGestureRecognizer {
    var swipe: TabSwipe?
}

private extension UIScrollView {
    var scrollsSideways: Bool {
        isScrollEnabled && contentSize.width + adjustedContentInset.left + adjustedContentInset.right > bounds.width + 1
    }
}

private final class Transitions: NSObject, UITabBarControllerDelegate {
    weak var swipe: TabSwipe?
    nonisolated(unsafe) weak var forward: (any UITabBarControllerDelegate)?

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (forward?.responds(to: selector) ?? false)
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        if let forward, forward.responds(to: selector) { return forward }
        return super.forwardingTarget(for: selector)
    }

    func tabBarController(_ tabBarController: UITabBarController,
                          animationControllerForTransitionFrom fromVC: UIViewController,
                          to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        if let slide = swipe?.animator(from: fromVC, to: toVC) { return slide }
        return forward?.tabBarController?(tabBarController, animationControllerForTransitionFrom: fromVC, to: toVC)
    }

    func tabBarController(_ tabBarController: UITabBarController,
                          interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning)
        -> (any UIViewControllerInteractiveTransitioning)? {
        if let interaction = swipe?.interaction(for: animationController) { return interaction }
        return forward?.tabBarController?(tabBarController, interactionControllerFor: animationController)
    }
}

private final class Slide: NSObject, UIViewControllerAnimatedTransitioning {
    static let duration: TimeInterval = 0.25

    let entersFromRight: Bool
    let fades: Bool
    var ended: (@MainActor (Bool) -> Void)?
    private var animator: UIViewPropertyAnimator?
    private var context: (any UIViewControllerContextTransitioning)?

    init(entersFromRight: Bool, fades: Bool) {
        self.entersFromRight = entersFromRight
        self.fades = fades
        super.init()
    }

    func transitionDuration(using context: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        Self.duration
    }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        propertyAnimator(using: context).startAnimation()
    }

    func interruptibleAnimator(using context: any UIViewControllerContextTransitioning) -> any UIViewImplicitlyAnimating {
        propertyAnimator(using: context)
    }

    func animationEnded(_ transitionCompleted: Bool) {
        ended?(transitionCompleted)
    }

    func propertyAnimator(using context: any UIViewControllerContextTransitioning) -> UIViewPropertyAnimator {
        if let animator { return animator }
        let animator = UIViewPropertyAnimator(duration: Self.duration, dampingRatio: 1)
        self.animator = animator
        self.context = context

        guard let from = context.view(forKey: .from), let to = context.view(forKey: .to),
              let toController = context.viewController(forKey: .to)
        else {
            animator.addAnimations {}
            animator.addCompletion { [self] _ in complete(removing: nil) }
            return animator
        }
        let container = context.containerView
        to.frame = context.finalFrame(for: toController)
        container.addSubview(to)
        let shift = entersFromRight ? container.bounds.width : -container.bounds.width
        let fades = fades
        if fades {
            to.alpha = 0
        } else {
            to.transform = CGAffineTransform(translationX: shift, y: 0)
        }
        animator.addAnimations {
            if fades {
                from.alpha = 0
                to.alpha = 1
            } else {
                from.transform = CGAffineTransform(translationX: -shift, y: 0)
                to.transform = .identity
            }
        }
        animator.addCompletion { [self] _ in
            let leaving = self.context?.transitionWasCancelled == true ? to : from
            leaving.transform = .identity
            leaving.alpha = 1
            complete(removing: to)
        }
        return animator
    }

    private func complete(removing incoming: UIView?) {
        guard let context else { return }
        self.context = nil
        let cancelled = context.transitionWasCancelled
        if cancelled { incoming?.removeFromSuperview() }
        context.completeTransition(!cancelled)
    }
}

private final class SwipeInteraction: NSObject, UIViewControllerInteractiveTransitioning {
    let slide: Slide
    private var context: (any UIViewControllerContextTransitioning)?
    private var animator: UIViewPropertyAnimator?
    private var progress: CGFloat = 0
    private var isStarting = true
    private var pendingEnd: (finishing: Bool, speed: CGFloat, distance: CGFloat)?

    init(slide: Slide) {
        self.slide = slide
        super.init()
    }

    var wantsInteractiveStart: Bool { true }

    func startInteractiveTransition(_ context: any UIViewControllerContextTransitioning) {
        self.context = context
        let animator = slide.propertyAnimator(using: context)
        animator.fractionComplete = progress
        self.animator = animator
        context.updateInteractiveTransition(progress)

        Task { @MainActor [self] in
            isStarting = false
            if let pendingEnd {
                end(finishing: pendingEnd.finishing, speed: pendingEnd.speed, distance: pendingEnd.distance)
            }
        }
    }

    func update(_ progress: CGFloat) {
        self.progress = progress
        guard pendingEnd == nil else { return }
        animator?.fractionComplete = progress
        context?.updateInteractiveTransition(progress)
    }

    func end(finishing: Bool, speed: CGFloat, distance: CGFloat) {
        guard let animator, let context, !isStarting else {
            pendingEnd = (finishing, speed, distance)
            return
        }
        pendingEnd = nil
        if finishing {
            context.finishInteractiveTransition()
        } else {
            context.cancelInteractiveTransition()
        }
        animator.isReversed = !finishing
        let left = (finishing ? 1 - animator.fractionComplete : animator.fractionComplete) * distance
        let towardsEnd = finishing ? speed : -speed
        let initial = left > 1 ? max(towardsEnd, 0) / left : 0
        animator.continueAnimation(withTimingParameters: UISpringTimingParameters(dampingRatio: 1,
                                                                                  initialVelocity: CGVector(dx: initial, dy: 0)),
                                   durationFactor: 0)
    }
}
