//
//  ChatBarPanel.swift
//  Thinspace
//
//  Created by alexcding on 2025-12-13.
//

import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class ChatBarPanel: NSPanel, NSWindowDelegate {
    private enum PresentationState {
        case hidden
        case showing
        case visible
        case hiding
    }

    /// Static so `init` can read the persisted size before `self` is available.
    static func storedContentSize(native: Bool, defaults: UserDefaults = .standard) -> NSSize {
        let width = defaults.double(forKey: (native ? UserDefaultsKeys.nativePanelWidth : .panelWidth).rawValue)
        return NSSize(
            width: boundedWidth(width, native: native),
            height: storedHeight(native: native, defaults: defaults)
        )
    }

    static func boundedWidth(_ width: CGFloat, native: Bool) -> CGFloat {
        guard width.isFinite, width > 0 else {
            return native ? Constants.nativeDefaultWidth : Constants.defaultWidth
        }
        return min(Constants.maxWidth, max(width, native ? Constants.nativeMinWidth : Constants.minWidth))
    }

    private var minimumContentWidth: CGFloat { native == nil ? Constants.minWidth : Constants.nativeMinWidth }

    private static func storedHeight(native: Bool, defaults: UserDefaults) -> CGFloat {
        guard !native else { return Constants.defaultHeight }
        let height = defaults.double(forKey: UserDefaultsKeys.panelHeight.rawValue)
        return height > 0 ? height : Constants.defaultHeight
    }

    private var initialContentHeight: CGFloat {
        Self.storedHeight(native: native != nil, defaults: .standard)
    }

    private var currentScreen: NSScreen? {
        let rect = frame
        return NSScreen.screen(containing: NSPoint(x: rect.midX, y: rect.midY))
    }

    private var isExpanded = false
    private var isStandalone = false
    private var composerHeight: CGFloat = 110
    private var changingContentSize = false
    private var presentationState: PresentationState = .hidden
    private var presentationGeneration = 0
    private var presentationFrame: NSRect?
    private var isProgrammaticTransition = false
    private var pendingConversationExpansion = false
    private var positionSaveTimer: Timer?
    private var sizeSaveTimer: Timer?
    private var pendingOrigin = NSPoint.zero
    private var pendingSize = NSSize.zero
    private var requestedWidth: CGFloat?
    private var clickOutsideMonitor: Any?
    private var outsidePress: NSPoint?
    private let session: ChatBarSession
    private var native: NativeComposer? { session.composer }
    private var webViewModel: WebViewModel? { session.browser }
    private weak var hostedContentView: NSView?
    private var glassEffectView: ChatBarGlassEffectView?
    private var appliedTint: (provider: LLMProvider, isPrivate: Bool)?
    private var hasCompletedInitialPresentation = false
    private let onRequestDismiss: () -> Void

    init(
        contentView hostedContentView: NSView,
        session: ChatBarSession,
        onRequestDismiss: @escaping () -> Void
    ) {
        let startingPanelSize = Self.panelSize(forContentSize: Self.storedContentSize(native: session.composer != nil))

        self.session = session
        self.onRequestDismiss = onRequestDismiss

        super.init(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: startingPanelSize.width,
                height: startingPanelSize.height
            ),
            styleMask: [.nonactivatingPanel, .resizable, .borderless],
            backing: .buffered,
            defer: false
        )

        let animationContainer = NSView(frame: contentLayoutRect)
        animationContainer.wantsLayer = true
        animationContainer.layer?.masksToBounds = false
        animationContainer.autoresizingMask = [.width, .height]

        let glassView = ChatBarGlassEffectView(frame: animationContainer.bounds)
        glassView.autoresizingMask = [.width, .height]
        glassEffectView = glassView

        // Keep the chrome behind the hosting view so Split can remove the
        // outer sheet of glass without reparenting a focused text editor.
        animationContainer.addSubview(glassView)
        hostedContentView.frame = animationContainer.bounds.insetBy(
            dx: Constants.glassRimWidth,
            dy: Constants.glassRimWidth
        )
        hostedContentView.autoresizingMask = [.width, .height]
        hostedContentView.wantsLayer = true
        hostedContentView.layer?.cornerRadius = Constants.innerCornerRadius
        hostedContentView.layer?.cornerCurve = .continuous
        hostedContentView.layer?.masksToBounds = true
        if session.composer != nil {
            // WindowServer can pass drags through the glass before AppKit
            // hit-tests the editor. Keep one alpha step under the native
            // content, leaving the transparent window margin untouched.
            hostedContentView.layer?.backgroundColor = NSColor.black.withAlphaComponent(1 / 255).cgColor
        }
        self.hostedContentView = hostedContentView
        animationContainer.addSubview(hostedContentView)
        self.contentView = animationContainer
        delegate = self

        configureWindow()
        configureAppearance()
        updateChatAppearance(provider: session.provider, isPrivateChat: session.isPrivate)

        guard let webViewModel else { return }
        webViewModel.onConversationStarted = { [weak self] in
            guard let self, self.isVisible else { return }
            if self.presentationState == .visible {
                self.expandToNormalSize()
            } else {
                self.pendingConversationExpansion = true
            }
        }
        webViewModel.onPrivateChatStateChanged = { [weak self] isActive in
            guard let self, let webViewModel = self.webViewModel else { return }
            self.updateChatAppearance(
                provider: webViewModel.provider,
                isPrivateChat: isActive
            )
        }
    }

    deinit {
        positionSaveTimer?.invalidate()
        sizeSaveTimer?.invalidate()
        // Backstop only; the monitor is normally removed on dismissal.
        if let clickOutsideMonitor {
            NSEvent.removeMonitor(clickOutsideMonitor)
        }
    }

    private func configureWindow() {
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .floating
        isMovable = true
        isMovableByWindowBackground = false
        // The coordinator owns this panel strongly and calls close() to release
        // it on idle; the NSWindow default of true would make that close an
        // over-release on an ARC-held property.
        isReleasedWhenClosed = false
        collectionBehavior.formUnion([.fullScreenAuxiliary, .canJoinAllSpaces])
        minSize = Self.panelSize(
            forContentSize: NSSize(
                width: minimumContentWidth,
                height: Constants.minHeight
            )
        )
        maxSize = Self.panelSize(
            forContentSize: NSSize(
                width: Constants.maxWidth,
                height: Constants.maxHeight
            )
        )

    }

    /// Installed only while the panel is on screen. A monitor left armed keeps
    /// waking the app for every click anywhere in the system, and the panel is
    /// cached for the app's lifetime, so `deinit` is not a timely teardown.
    private func installClickOutsideMonitor() {
        guard clickOutsideMonitor == nil else { return }
        // A Finder drag starts outside the panel. Only a complete click that
        // began and ended outside should dismiss it, never a drop or a release
        // left over from the action that summoned the panel.
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp]
        ) { [weak self] event in
            guard let self else { return }
            let start = self.outsidePress
            self.outsidePress = nil
            let point = NSEvent.mouseLocation
            guard self.isVisible, self.attachedSheet == nil, !self.frame.contains(point),
                  self.native?.isDropTargeted != true else { return }
            if event.type == .leftMouseDown {
                self.outsidePress = point
            } else if let start, hypot(start.x - point.x, start.y - point.y) < 5 {
                self.onRequestDismiss()
            }
        }
    }

    private func removeClickOutsideMonitor() {
        outsidePress = nil
        guard let clickOutsideMonitor else { return }
        NSEvent.removeMonitor(clickOutsideMonitor)
        self.clickOutsideMonitor = nil
    }

    private func configureAppearance() {
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        animationBehavior = .none
    }

    private func updateChatAppearance(
        provider: LLMProvider,
        isPrivateChat: Bool
    ) {
        if let appliedTint, appliedTint.isPrivate == isPrivateChat,
           isPrivateChat || appliedTint.provider == provider { return }
        appliedTint = (provider, isPrivateChat)
        glassEffectView?.tintColor = isPrivateChat
            ? Constants.privateChatTintColor
            : Constants.normalChatTintColor(for: provider, native: native != nil)
    }

    /// Resolves the correct size before the panel's final presentation frame is
    /// calculated.
    func prepareForPresentation() {
        guard !isProgrammaticTransition else { return }
        updateComposerLayout(height: nil)
        presentationFrame = frame
    }

    /// Places the panel for the configured `PanelPosition`. Called after
    /// `prepareForPresentation()`, which settles the size that `contentBoxSize`
    /// derives from — the order is load-bearing. Deliberately not folded into
    /// `prepareForPresentation`: its `isProgrammaticTransition` guard must not
    /// gate positioning, or a show arriving during an expand/dismiss animation
    /// would silently skip it.
    ///
    /// `force` is the "panel was just created" case (and the Settings reset),
    /// which must reposition even when the user chose Remember Last.
    func positionForPresentation(force: Bool) {
        let position = PanelPosition.current
        guard force || (!isVisible && position != .rememberLast) else { return }
        // The screen guard sits before the Remember Last branch on purpose: a
        // no-screen state skips the saved-origin restore too, exactly as the
        // coordinator's placement always has.
        guard let screen = NSScreen.screenAtMouseLocation() ?? NSScreen.main else {
            return
        }

        if position == .rememberLast {
            let defaults = UserDefaults.standard
            if defaults.object(forKey: UserDefaultsKeys.panelX.rawValue) != nil,
               defaults.object(forKey: UserDefaultsKeys.panelY.rawValue) != nil {
                let saved = NSPoint(
                    x: defaults.double(forKey: UserDefaultsKeys.panelX.rawValue),
                    y: defaults.double(forKey: UserDefaultsKeys.panelY.rawValue)
                )
                let center = NSPoint(
                    x: saved.x + contentBoxSize.width / 2,
                    y: saved.y + contentBoxSize.height / 2
                )
                if NSScreen.screenStrictly(containing: center) != nil {
                    setPresentationContentOrigin(saved)
                    return
                }
            }
        }

        let origin = screen.point(
            for: contentBoxSize,
            position: position,
            dockOffset: Constants.dockOffset
        )
        setPresentationContentOrigin(origin)
    }

    /// Deferred one run-loop turn. `presentAnimated` has already attached the
    /// shared WKWebView by then, but callers queue work behind this focus —
    /// the captured-selection insert in `AppCoordinator.showChatBar` relies on
    /// running after it — so the deferral is part of the ordering contract.
    func focusComposer() {
        if let native { native.requestFocus(); return }
        let generation = presentationGeneration
        let destination = webViewModel?.composerGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentationGeneration == generation,
                  self.webViewModel?.composerGeneration == destination,
                  self.webViewModel?.loadFailure == nil,
                  self.shouldDismissOnToggle, self.isKeyWindow, self.attachedSheet == nil
            else { return }
            if let view = self.webViewModel?.wkWebView, view.window === self,
               self.firstResponder === self || self.firstResponder == nil {
                self.makeFirstResponder(view)
            }
            self.webViewModel?.focusComposer()
        }
    }

    /// Positions the inner app at the requested origin. The glass rim extends
    /// outward from that content box and does not change its saved placement.
    /// Every programmatic move must route through here, never a raw
    /// `setFrameOrigin`: cancelling `positionSaveTimer` and bracketing the move
    /// in `isProgrammaticTransition` is what stops `windowDidMove` from
    /// re-persisting the origin.
    private func setPresentationContentOrigin(_ origin: NSPoint) {
        positionSaveTimer?.invalidate()
        let targetOrigin = Self.panelOrigin(forContentOrigin: origin)
        guard frame.origin != targetOrigin else {
            presentationFrame = frame
            return
        }
        isProgrammaticTransition = true
        setFrameOrigin(targetOrigin)
        presentationFrame = frame
        isProgrammaticTransition = false
    }

    /// The web app's dimensions, excluding the Liquid Glass chrome.
    private var contentBoxSize: NSSize {
        Self.contentSize(forPanelSize: frame.size)
    }

    /// Settings changes only the content width. Keep the existing vertical
    /// anchor and any expanded transcript, even if a transition is in flight.
    func applyContentWidth(_ width: CGFloat) {
        if sizeSaveTimer?.isValid == true {
            sizeSaveTimer?.invalidate()
            if native == nil {
                UserDefaults.standard.set(pendingSize.height, forKey: UserDefaultsKeys.panelHeight.rawValue)
            }
        }
        requestedWidth = width
        applyRequestedWidth()
    }

    private func applyRequestedWidth() {
        guard let width = requestedWidth, !isProgrammaticTransition else { return }
        requestedWidth = nil
        let next = Self.frameForWidth(width, from: frame, position: .current, visible: currentScreen?.visibleFrame)
        guard next != frame else { return }
        changingContentSize = true
        setFrame(next, display: isVisible)
        presentationFrame = frame
        changingContentSize = false
    }

    static func frameForWidth(_ width: CGFloat, from frame: NSRect, position: PanelPosition, visible: NSRect?) -> NSRect {
        var target = frame
        target.size.width = width + Constants.chromeExpansion
        switch position {
        case .bottomCenter: target.origin.x = frame.midX - target.width / 2
        case .bottomRight: target.origin.x = frame.maxX - target.width
        case .bottomLeft, .rememberLast: break
        }
        if let visible {
            target.origin.x = max(visible.minX, min(target.minX, visible.maxX - target.width))
        }
        return target
    }

    var shouldDismissOnToggle: Bool {
        presentationState == .showing || presentationState == .visible
    }

    /// True only when the user has already dismissed the panel. Suspension can
    /// fire while a presented panel is merely occluded (display sleep, screen
    /// lock, ⌘H); releasing it then would make the user's open panel vanish.
    var isReleasableWhenIdle: Bool {
        presentationState == .hidden && !isVisible
    }

    /// Flushes state that lives only in the live NSPanel before the coordinator
    /// drops it: a width chosen while expanded is committed by the collapse
    /// (hidden window, so nothing visibly animates), and any debounced
    /// geometry save — which `deinit` would cancel — is written out now.
    func prepareForIdleRelease() {
        removeClickOutsideMonitor()
        if isExpanded { resetToInitialSize() }
        positionSaveTimer?.invalidate()
        sizeSaveTimer?.invalidate()

        Self.saveSize(contentBoxSize, native: native != nil)
        if PanelPosition.current == .rememberLast {
            Self.saveOrigin(Self.contentOrigin(forPanelOrigin: frame.origin))
        }
    }

    func presentAnimated() {
        presentationGeneration += 1
        let generation = presentationGeneration

        if presentationState == .visible, isVisible {
            native?.presented = true
            InteractionMetrics.shared.willReveal()
            makeKeyAndOrderFront(nil)
            return
        }

        let wasVisible = isVisible
        presentationState = .showing
        isProgrammaticTransition = true
        positionSaveTimer?.invalidate()
        installClickOutsideMonitor()

        let finalFrame = presentationFrame ?? frame
        presentationFrame = finalFrame

        // Keep the window frame stationary at its final resting rect so the
        // appear transition never invokes NSWindow frame-animation IPC or
        // forces NSGlassEffectView to resample screen bounds every tick.
        if frame != finalFrame {
            setFrame(finalFrame, display: false)
        }

        let needsTransparentStaging = !wasVisible && (
            !hasCompletedInitialPresentation
                || (native == nil && webViewModel?.wkWebView.window !== self)
                || contentView?.needsLayout == true
        )

        if !wasVisible {
            resetAnimationLayers()
            alphaValue = 0
        }

        makeKeyAndOrderFront(nil)

        if needsTransparentStaging {
            // Cold panel or freshly reparented WKWebView: build SwiftUI layout
            // and attach the shared WebView while still transparent so those
            // passes never eat the opening frames of the GPU spring animation.
            layoutIfNeeded()
            displayIfNeeded()
            CATransaction.flush()
            hasCompletedInitialPresentation = true

            // A rapid dismiss and reopen can return to .showing before this
            // runs. Only the newest reveal owns the animation and final frame.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.presentationGeneration == generation,
                      self.presentationState == .showing, self.isVisible else {
                    return
                }
                self.runShowTransition(
                    finalFrame: finalFrame,
                    fromLivePresentation: false
                )
            }
        } else {
            hasCompletedInitialPresentation = true
            runShowTransition(
                finalFrame: finalFrame,
                fromLivePresentation: wasVisible
            )
        }
    }

    func dismissAnimated() {
        native?.setPickerOpen(false)
        if native == nil { webViewModel?.cancelDialog(in: self) }
        presentationGeneration += 1
        let generation = presentationGeneration
        // Dropped up front so a click landing during the hide animation cannot
        // request a second dismissal.
        removeClickOutsideMonitor()

        guard isVisible else {
            native?.presented = false
            resetAnimationLayers()
            presentationState = .hidden
            isProgrammaticTransition = false
            alphaValue = 1
            return
        }

        presentationState = .hiding
        isProgrammaticTransition = true
        positionSaveTimer?.invalidate()

        let finalFrame = presentationFrame ?? frame
        presentationFrame = finalFrame
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if isStandalone, !reduceMotion, let native {
            // Complete on the last rendered frame, including a partial reversal.
            // AppKit can suspend rendering for an occluded window. In that case
            // still release the panel after the gesture and a few display ticks.
            let duration = ChatBarLens.closeDuration
            let finish: @MainActor @Sendable () -> Void = { [weak self] in
                guard let self, self.presentationState == .hiding else { return }
                self.completeDismiss(generation: generation, finalFrame: finalFrame)
            }
            withAnimation(Animation(LensTiming(duration: duration)), completionCriteria: .removed) {
                native.presented = false
            } completion: {
                finish()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.06, execute: finish)
            return
        }

        native?.presented = false
        if reduceMotion || contentView?.layer == nil {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Constants.reducedMotionHideDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.completeDismiss(
                        generation: generation,
                        finalFrame: finalFrame
                    )
                }
            }
            return
        }

        guard let glassLayer = contentView?.layer else { return }

        let currentGlassTransform = glassLayer.presentation()?.transform ?? glassLayer.transform
        let hideTransform = Self.hideTransform(for: glassLayer)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glassLayer.removeAnimation(forKey: Constants.transformAnimationKey)
        glassLayer.transform = hideTransform

        // If dismissed mid-show, freeze the inner content layer at its live
        // presentation values so it does not jump while the whole card tucks away.
        if let contentLayer = hostedContentView?.layer {
            let live = contentLayer.presentation() ?? contentLayer
            let liveContentTransform = live.transform
            let liveContentOpacity = live.opacity
            contentLayer.removeAnimation(forKey: Constants.contentTransformAnimationKey)
            contentLayer.removeAnimation(forKey: Constants.contentOpacityAnimationKey)
            contentLayer.transform = liveContentTransform
            contentLayer.opacity = liveContentOpacity
        }
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                self?.completeDismiss(
                    generation: generation,
                    finalFrame: finalFrame
                )
            }
        }

        let transformAnimation = CABasicAnimation(keyPath: "transform")
        transformAnimation.fromValue = NSValue(caTransform3D: currentGlassTransform)
        transformAnimation.toValue = NSValue(caTransform3D: hideTransform)
        transformAnimation.duration = Constants.hideDuration
        transformAnimation.timingFunction = CAMediaTimingFunction(
            controlPoints: 0.36, 0.0, 0.85, 0.65
        )
        glassLayer.add(transformAnimation, forKey: Constants.transformAnimationKey)
        CATransaction.commit()

        // Fade the window + native macOS shadow slightly ahead of completion so
        // the panel is fully invisible before orderOut(nil).
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Constants.hideOpacityDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }
    }

    /// Window-to-window switching is intentionally immediate. It avoids
    /// coupling the Chat Bar's transition to main-window presentation or
    /// moving the shared WKWebView while either window is mid-transition.
    func dismissImmediately() {
        native?.setPickerOpen(false)
        native?.presented = false
        if native == nil { webViewModel?.cancelDialog(in: self) }
        presentationGeneration += 1
        positionSaveTimer?.invalidate()
        removeClickOutsideMonitor()
        let finalFrame = presentationFrame ?? frame

        cancelWindowAlphaAnimation(finalAlpha: 1)
        resetAnimationLayers()
        orderOut(nil)
        if frame != finalFrame {
            setFrame(finalFrame, display: false)
        }
        alphaValue = 1
        presentationFrame = finalFrame
        isProgrammaticTransition = false
        presentationState = .hidden
        applyRequestedWidth()
    }

    private func runShowTransition(
        finalFrame: NSRect,
        fromLivePresentation: Bool
    ) {
        InteractionMetrics.shared.willReveal()
        let generation = presentationGeneration
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if isStandalone, !reduceMotion, let native {
            // Settle the measured size of a restored draft before starting
            // the morph. A simultaneous AppKit resize cancels its first frames.
            completeShow(generation: generation, finalFrame: finalFrame)
            if frame.size != finalFrame.size { layoutIfNeeded() }
            withAnimation(Animation(LensTiming(duration: ChatBarLens.openDuration))) {
                native.presented = true
            }
            return
        }

        native?.presented = true
        if reduceMotion || isStandalone || contentView?.layer == nil {
            // Fresh presentations already reset the layers before ordering in.
            if fromLivePresentation { resetAnimationLayers() }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Constants.reducedMotionShowDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 1
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.completeShow(
                        generation: generation,
                        finalFrame: finalFrame
                    )
                }
            }
            return
        }

        guard let glassLayer = contentView?.layer else { return }

        let startGlassTransform = fromLivePresentation
            ? (glassLayer.presentation()?.transform ?? glassLayer.transform)
            : Self.showTransform(for: glassLayer)

        let contentLayer = hostedContentView?.layer
        let liveContent = fromLivePresentation ? (contentLayer?.presentation() ?? contentLayer) : nil
        let startContentTransform = liveContent?.transform ?? contentLayer.map { Self.contentShowTransform(for: $0) }
        let startContentOpacity: Float = liveContent?.opacity ?? 0

        // When reversing a dismissal, sample the live values before resetting
        // the model layers to their final state.
        if fromLivePresentation { resetAnimationLayers() }

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                self?.completeShow(
                    generation: generation,
                    finalFrame: finalFrame
                )
            }
        }

        let glassSpring = Self.makeShowSpringAnimation(
            from: startGlassTransform,
            stiffness: Constants.showSpringStiffness,
            damping: Constants.showSpringDamping,
            initialVelocity: Constants.showSpringInitialVelocity
        )
        glassLayer.add(glassSpring, forKey: Constants.transformAnimationKey)

        if let contentLayer, let startContentTransform {
            let contentSpring = Self.makeShowSpringAnimation(
                from: startContentTransform,
                stiffness: Constants.contentSpringStiffness,
                damping: Constants.contentSpringDamping,
                initialVelocity: Constants.contentSpringInitialVelocity
            )
            contentLayer.add(contentSpring, forKey: Constants.contentTransformAnimationKey)

            let contentFade = CABasicAnimation(keyPath: "opacity")
            contentFade.fromValue = startContentOpacity
            contentFade.toValue = Float(1)
            contentFade.duration = Constants.contentShowOpacityDuration
            contentFade.timingFunction = CAMediaTimingFunction(
                controlPoints: 0.2, 0.0, 0.0, 1.0
            )
            contentLayer.add(contentFade, forKey: Constants.contentOpacityAnimationKey)
        }
        CATransaction.commit()

        // Reveal the window + native macOS shadow quickly so the GPU spring
        // settle plays at full visual crispness.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Constants.showOpacityDuration
            context.timingFunction = CAMediaTimingFunction(
                controlPoints: 0.18, 0.0, 0.0, 1.0
            )
            animator().alphaValue = 1
        }
    }

    private func completeShow(generation: Int, finalFrame: NSRect) {
        guard generation == presentationGeneration else { return }

        alphaValue = 1
        presentationFrame = finalFrame
        isProgrammaticTransition = false
        presentationState = .visible
        applyRequestedWidth()
        updateComposerLayout(height: nil)

        if pendingConversationExpansion {
            pendingConversationExpansion = false
            expandToNormalSize()
        }
    }

    private func completeDismiss(generation: Int, finalFrame: NSRect) {
        guard generation == presentationGeneration else { return }

        orderOut(nil)
        cancelWindowAlphaAnimation(finalAlpha: 1)
        resetAnimationLayers()
        if frame != finalFrame {
            setFrame(finalFrame, display: false)
        }
        alphaValue = 1
        presentationFrame = finalFrame
        isProgrammaticTransition = false
        presentationState = .hidden
        applyRequestedWidth()
    }

    private func cancelWindowAlphaAnimation(finalAlpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            animator().alphaValue = finalAlpha
        }
    }

    private func resetAnimationLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let glassLayer = contentView?.layer {
            glassLayer.removeAnimation(forKey: Constants.transformAnimationKey)
            glassLayer.transform = CATransform3DIdentity
        }
        if let contentLayer = hostedContentView?.layer {
            contentLayer.removeAnimation(forKey: Constants.contentTransformAnimationKey)
            contentLayer.removeAnimation(forKey: Constants.contentOpacityAnimationKey)
            contentLayer.transform = CATransform3DIdentity
            contentLayer.opacity = 1
        }
        CATransaction.commit()
    }

    private static func makeShowSpringAnimation(
        from startTransform: CATransform3D,
        stiffness: CGFloat,
        damping: CGFloat,
        initialVelocity: CGFloat
    ) -> CASpringAnimation {
        let spring = CASpringAnimation(keyPath: "transform")
        spring.mass = Constants.springMass
        spring.stiffness = stiffness
        spring.damping = damping
        spring.initialVelocity = initialVelocity
        spring.fromValue = NSValue(caTransform3D: startTransform)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.duration = spring.settlingDuration
        return spring
    }

    private static func showTransform(for layer: CALayer) -> CATransform3D {
        let scaleY = adaptiveVerticalScale(
            forHeight: layer.bounds.height,
            travel: Constants.showVerticalTravel
        )
        return pivotedScaleTransform(
            bounds: layer.bounds,
            anchorPoint: layer.anchorPoint,
            scaleX: Constants.showHorizontalScale,
            scaleY: scaleY,
            pivot: Constants.animationPivot
        )
    }

    private static func hideTransform(for layer: CALayer) -> CATransform3D {
        let scaleY = adaptiveVerticalScale(
            forHeight: layer.bounds.height,
            travel: Constants.hideVerticalTravel
        )
        return pivotedScaleTransform(
            bounds: layer.bounds,
            anchorPoint: layer.anchorPoint,
            scaleX: Constants.hideHorizontalScale,
            scaleY: scaleY,
            pivot: Constants.animationPivot
        )
    }

    private static func contentShowTransform(for layer: CALayer) -> CATransform3D {
        pivotedScaleTransform(
            bounds: layer.bounds,
            anchorPoint: layer.anchorPoint,
            scaleX: Constants.contentShowScale,
            scaleY: Constants.contentShowScale,
            pivot: Constants.contentAnimationPivot
        )
    }

    /// A provider switch always opens the new provider's home page.
    ///
    /// The tint update must stay the first statement: `resetToInitialSize`
    /// ends in `setFrame(display: true)`, the only forced display in the
    /// sequence, and tinting after it could paint one stale-colour frame.
    func providerDidSwitch() {
        updateChatAppearance(provider: session.provider, isPrivateChat: session.isPrivate)
        updateComposerLayout(height: nil)
        if native == nil { resetToInitialSize() }
        if isVisible { focusComposer() }
    }

    /// The floating native composer grows into a transcript on the first turn.
    /// Website sessions always use a complete browser surface.
    func updateComposerLayout(height: CGFloat?) {
        if let height { composerHeight = height }
        guard !isProgrammaticTransition,
              presentationState != .hiding else { return }
        if let native {
            updateChatAppearance(provider: native.provider, isPrivateChat: native.isTemporary)
        }
        let nativeConversation = native?.hasConversation
        let compact = nativeConversation == false
        let changed = isStandalone != compact
        isStandalone = compact
        if changed {
            glassEffectView?.isHidden = compact
            hasShadow = !compact
            invalidateShadow()
        }
        let contentHeight = composerHeight + 10
        if compact {
            isExpanded = false
            pendingConversationExpansion = false
            resizeContent(to: contentHeight, minimum: contentHeight)
        } else {
            let minimum = native != nil
                ? max(Constants.minHeight, contentHeight + 130) : Constants.minHeight
            let showResponse = nativeConversation ?? webViewModel?.isInConversation ?? false
            if showResponse && !isExpanded {
                expandToNormalSize()
            }
            if !showResponse && (changed || isExpanded) {
                isExpanded = false
                resizeContent(to: initialContentHeight, minimum: minimum)
            } else {
                resizeContent(to: contentBoxSize.height, minimum: minimum)
            }
        }
    }

    private func resizeContent(to height: CGFloat, minimum: CGFloat) {
        let margin = Constants.chromeExpansion
        let visible = currentScreen?.visibleFrame
        let limit = min(visible?.height ?? maxSize.height, maxSize.height)
        let target = min(limit, max(minimum, height) + margin)
        changingContentSize = true
        defer { changingContentSize = false }
        let required = NSSize(width: minimumContentWidth + margin, height: min(limit, minimum + margin))
        if minSize != required { minSize = required }
        guard abs(frame.height - target) >= 1 else {
            presentationFrame = frame
            return
        }
        var rect = frame
        rect.size.height = target
        if let visible {
            rect.origin.y = min(max(visible.minY, rect.minY), visible.maxY - target)
        }
        presentationFrame = rect
        setFrame(rect, display: false)
    }

    /// Grows in a single step, never an animated resize: every step of a
    /// window-frame animation resizes the live WKWebView, and each resize
    /// makes the provider page lay itself out again at the new viewport.
    ///
    /// The `setFrame` posts `windowDidResize` synchronously with the final
    /// frame, so there is no intermediate size for that handler to record, and
    /// `isExpanded` is already set, so the expanded height is never persisted
    /// as the user's chosen size.
    private func expandToNormalSize() {
        guard !isExpanded, !isStandalone, let screen = currentScreen else { return }
        isExpanded = true

        let currentFrame = frame
        let visible = screen.visibleFrame
        let initialHeight = initialContentHeight + Constants.chromeExpansion
        let automaticHeight = min(
            visible.height * Constants.expandedScreenRatio,
            Constants.maxAutomaticExpandedHeight
        ) + Constants.chromeExpansion
        let maxAvailableHeight = visible.maxY - currentFrame.origin.y
        let targetHeight = min(
            automaticHeight,
            maxAvailableHeight - Constants.topPadding
        )
        let clampedHeight = min(visible.height, max(targetHeight, initialHeight, minSize.height))
        let targetFrame = NSRect(
            x: currentFrame.origin.x,
            y: min(currentFrame.origin.y, visible.maxY - clampedHeight),
            width: currentFrame.width,
            height: clampedHeight
        )
        presentationFrame = targetFrame
        setFrame(targetFrame, display: true)
    }

    func resetToInitialSize() {
        if isStandalone {
            updateComposerLayout(height: nil)
            return
        }
        isExpanded = false
        // Invalidates any in-flight show or hide so its completion cannot
        // restore the frame or layer state it captured before this collapse.
        presentationGeneration += 1
        isProgrammaticTransition = false
        if isVisible {
            cancelWindowAlphaAnimation(finalAlpha: 1)
            resetAnimationLayers()
            alphaValue = 1
            presentationState = .visible
        } else {
            resetAnimationLayers()
            presentationState = .hidden
        }
        let currentFrame = frame
        let targetFrame = NSRect(
            x: currentFrame.origin.x,
            y: currentFrame.origin.y,
            width: currentFrame.width,
            height: initialContentHeight + Constants.chromeExpansion
        )
        presentationFrame = targetFrame
        setFrame(targetFrame, display: true)
    }

    // MARK: - NSWindowDelegate

    private static func saveSize(_ size: NSSize, native: Bool) {
        if native {
            UserDefaults.standard.set(size.width, forKey: UserDefaultsKeys.nativePanelWidth.rawValue)
        } else {
            UserDefaults.standard.set(size.width, forKey: UserDefaultsKeys.panelWidth.rawValue)
            UserDefaults.standard.set(size.height, forKey: UserDefaultsKeys.panelHeight.rawValue)
        }
    }

    private static func saveOrigin(_ origin: NSPoint) {
        UserDefaults.standard.set(origin.x, forKey: UserDefaultsKeys.panelX.rawValue)
        UserDefaults.standard.set(origin.y, forKey: UserDefaultsKeys.panelY.rawValue)
    }

    func windowDidResize(_ notification: Notification) {
        guard !changingContentSize else { return }
        if !isProgrammaticTransition {
            presentationFrame = frame
        }
        let isNative = native != nil
        guard isNative ? inLiveResize : (!isExpanded && !isStandalone) else { return }
        // Keep the last eligible size even if an automatic expansion happens
        // before the timer fires. A live drag only retimes one pending save.
        pendingSize = contentBoxSize
        if let sizeSaveTimer, sizeSaveTimer.isValid {
            sizeSaveTimer.fireDate = Date(timeIntervalSinceNow: Constants.sizeSaveDebounce)
            return
        }
        let timer = Timer(timeInterval: Constants.sizeSaveDebounce, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Self.saveSize(self.pendingSize, native: isNative)
            }
        }
        sizeSaveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticTransition, !changingContentSize else { return }
        presentationFrame = frame
        guard PanelPosition.current == .rememberLast else { return }

        pendingOrigin = Self.contentOrigin(forPanelOrigin: frame.origin)
        if let positionSaveTimer, positionSaveTimer.isValid {
            positionSaveTimer.fireDate = Date(timeIntervalSinceNow: Constants.positionSaveDebounce)
            return
        }
        let timer = Timer(timeInterval: Constants.positionSaveDebounce, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Self.saveOrigin(self.pendingOrigin)
            }
        }
        positionSaveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: - Keyboard Handling

    override func cancelOperation(_ sender: Any?) {
        guard attachedSheet == nil else { return }
        if native?.pickerOpen == true {
            native?.setPickerOpen(false)
            native?.requestFocus()
            return
        }
        if native?.editingMessageID != nil {
            native?.cancelEditing()
            return
        }
        onRequestDismiss()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([
            .command,
            .shift,
            .option,
            .control
        ])
        let key = event.charactersIgnoringModifiers?.lowercased()

        if modifiers == [.command],
           let provider = LLMProvider.allCases.first(where: { String($0.switchShortcut) == key }) {
            AppCoordinator.shared.switchProvider(to: provider)
            return true
        }

        if key == "\r", modifiers == [.command, .shift], native != nil {
            AppCoordinator.shared.expandToMainWindow()
            return true
        }

        if key == "r", modifiers == [.command] {
            if let native { native.refresh() } else { webViewModel?.reload() }
            return true
        }

        if key == "n", modifiers == [.command] {
            if let native { native.newChat() } else {
                webViewModel?.openNewChat()
                resetToInitialSize()
            }
            return true
        }

        if key == "n", modifiers == [.command, .shift] {
            if let native { native.toggleTemporary() } else { webViewModel?.startOrExitPrivateChat() }
            return true
        }

        if key == "f", modifiers == [.command], native != nil {
            AppCoordinator.shared.searchNativeChats()
            return true
        }

        if key == ".", modifiers == [.command] {
            AppCoordinator.shared.toggleSidebar()
            return true
        }

        return super.performKeyEquivalent(with: event)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    nonisolated static func panelSize(forContentSize size: NSSize) -> NSSize {
        NSSize(
            width: size.width + Constants.chromeExpansion,
            height: size.height + Constants.chromeExpansion
        )
    }

    nonisolated static func contentSize(forPanelSize size: NSSize) -> NSSize {
        NSSize(
            width: size.width - Constants.chromeExpansion,
            height: size.height - Constants.chromeExpansion
        )
    }

    nonisolated static func panelOrigin(forContentOrigin origin: NSPoint) -> NSPoint {
        NSPoint(
            x: origin.x - Constants.glassRimWidth,
            y: origin.y - Constants.glassRimWidth
        )
    }

    nonisolated static func contentOrigin(forPanelOrigin origin: NSPoint) -> NSPoint {
        NSPoint(
            x: origin.x + Constants.glassRimWidth,
            y: origin.y + Constants.glassRimWidth
        )
    }

    /// Computes a height-adaptive vertical scale so compact and expanded panels
    /// share a consistent upward bloom distance without ever exceeding bounds.
    nonisolated static func adaptiveVerticalScale(
        forHeight height: CGFloat,
        travel: CGFloat
    ) -> CGFloat {
        let safeHeight = max(height, 1)
        let raw = 1 - (travel / safeHeight)
        return min(max(raw, Constants.minVerticalScale), Constants.maxVerticalScale)
    }

    /// Builds a 2D GPU scale transform anchored at a normalized point inside
    /// `bounds` without mutating `layer.anchorPoint` (which AppKit owns).
    /// For all `scaleX, scaleY <= 1` and `pivot` within `[0, 1]^2`, every
    /// transformed corner stays strictly inside `bounds`, preventing clipping
    /// against the stationary window backing store.
    nonisolated static func pivotedScaleTransform(
        bounds: CGRect,
        anchorPoint: CGPoint,
        scaleX: CGFloat,
        scaleY: CGFloat,
        pivot: CGPoint
    ) -> CATransform3D {
        let dx = (pivot.x - anchorPoint.x) * bounds.width
        let dy = (pivot.y - anchorPoint.y) * bounds.height
        let toOrigin = CATransform3DMakeTranslation(-dx, -dy, 0)
        let scale = CATransform3DMakeScale(scaleX, scaleY, 1)
        let fromOrigin = CATransform3DMakeTranslation(dx, dy, 0)
        return CATransform3DConcat(CATransform3DConcat(toOrigin, scale), fromOrigin)
    }
}

extension ChatBarPanel {
    struct Constants {
        /// Vertical inset above the Dock for the bottom panel positions.
        static let dockOffset: CGFloat = 50
        static let nativeDefaultWidth: CGFloat = 488
        static let nativeMinWidth: CGFloat = 384
        static let defaultWidth: CGFloat = 620
        static let defaultHeight: CGFloat = 200
        static let minWidth: CGFloat = 440
        static let minHeight: CGFloat = 150
        static let maxWidth: CGFloat = 900
        static let maxHeight: CGFloat = 900
        static let glassRimWidth: CGFloat = 10
        static let chromeExpansion: CGFloat = glassRimWidth * 2
        static let cornerRadius: CGFloat = 30
        static let innerCornerRadius: CGFloat = cornerRadius - glassRimWidth
        static let privateChatTintColor = PrivateChatStyle.panelTint

        static func normalChatTintColor(for provider: LLMProvider, native: Bool = false) -> NSColor {
            switch provider {
            case .gemini:
                return NSColor.systemBlue.withAlphaComponent(native ? 0.39 : 0.10)
            case .claude:
                return NSColor.systemOrange.withAlphaComponent(native ? 0.42 : 0.10)
            case .chatgpt:
                return NSColor.white.withAlphaComponent(native ? 0.31 : 0.10)
            }
        }
        static let expandedScreenRatio: CGFloat = 0.7
        static let maxAutomaticExpandedHeight: CGFloat = 600
        static let springMass: CGFloat = 1.0
        /// Critically damped (zeta >= 1.0) with initialVelocity < sqrt(stiffness)
        /// so the GPU spring launches immediately and settles with zero overshoot
        /// past the stationary window bounds.
        static let showSpringStiffness: CGFloat = 520
        static let showSpringDamping: CGFloat = 45.7
        static let showSpringInitialVelocity: CGFloat = 7.0
        static let contentSpringStiffness: CGFloat = 420
        static let contentSpringDamping: CGFloat = 41.1
        static let contentSpringInitialVelocity: CGFloat = 4.5
        static let showOpacityDuration: TimeInterval = 0.11
        static let contentShowOpacityDuration: TimeInterval = 0.13
        static let hideDuration: TimeInterval = 0.13
        static let hideOpacityDuration: TimeInterval = 0.11
        static let reducedMotionShowDuration: TimeInterval = 0.10
        static let reducedMotionHideDuration: TimeInterval = 0.08
        static let showHorizontalScale: CGFloat = 0.925
        static let hideHorizontalScale: CGFloat = 0.945
        static let contentShowScale: CGFloat = 0.97
        static let showVerticalTravel: CGFloat = 28
        static let hideVerticalTravel: CGFloat = 20
        static let minVerticalScale: CGFloat = 0.86
        static let maxVerticalScale: CGFloat = 0.96
        /// Anchored near bottom-center so the capsule blooms upward from below
        /// while staying strictly inside the window's bounds.
        static let animationPivot = CGPoint(x: 0.5, y: 0.08)
        static let contentAnimationPivot = CGPoint(x: 0.5, y: 0.42)
        static let transformAnimationKey = "chatBar.glassTransform"
        static let contentTransformAnimationKey = "chatBar.contentTransform"
        static let contentOpacityAnimationKey = "chatBar.contentOpacity"
        static let topPadding: CGFloat = 20
        static let positionSaveDebounce: TimeInterval = 0.3
        static let sizeSaveDebounce: TimeInterval = 0.3
    }
}

/// A single system-rendered glass surface forms chrome outside the web app's
/// persisted content box, so adding the rim never shrinks the website.
private final class ChatBarGlassEffectView: NSGlassEffectView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureGlass()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureGlass()
    }

    private func configureGlass() {
        style = .regular
        cornerRadius = ChatBarPanel.Constants.cornerRadius
        // NSGlassEffectView rounds its material, but the hosted hierarchy also
        // needs an outer clip to prevent a square window edge from leaking
        // through at the transparent corners.
        wantsLayer = true
        layer?.cornerRadius = ChatBarPanel.Constants.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }
}
