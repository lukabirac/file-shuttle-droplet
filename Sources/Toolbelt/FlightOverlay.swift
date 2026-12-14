//
//  FlightOverlay.swift
//  Toolbelt
//
//  The flight of the file icons between Finder and the notch.
//
//  This is the one place Toolbelt draws outside Droppy's surfaces: the icons
//  have to cross the screen from a Finder window to the notch, which no
//  DroppyKit surface reaches. The panel is click-through, transparent, never
//  key, and lives for the length of one flight (well under a second), then it
//  is ordered out and released. `droppykit lint` reports it as `own-window`;
//  this droplet is built for local use, not the Store.
//

import AppKit
import QuartzCore

@MainActor
final class FlightOverlay {
    enum Direction {
        /// From a point on screen up into the notch (a cut).
        case intoNotch
        /// From the notch down to a point on screen (a paste).
        case outOfNotch
    }

    /// What is at the notch end of the flight.
    enum NotchEnd {
        /// The closed notch: the icons shrink to nothing and slip under it.
        case closedNotch
        /// The stack on the open shelf, `side` points across: the icons keep
        /// that size and fly above the shelf, so they land on the stack.
        case shelfStack(side: CGFloat)
    }

    private var panels: [NSPanel] = []

    /// How long a flight of `count` icons takes, start to last landing.
    static func duration(_ direction: Direction, count: Int) -> TimeInterval {
        (direction == .intoNotch ? 0.58 : 0.62) + 0.055 * Double(max(0, min(count, 3) - 1))
    }

    /// Flies up to three icons between `point` and `notch`, both in Cocoa
    /// screen coordinates (origin at the bottom left of the primary display).
    func fly(
        _ images: [NSImage],
        between point: CGPoint,
        and notch: CGPoint,
        direction: Direction,
        notchEnd: NotchEnd = .closedNotch,
        on screen: NSScreen
    ) {
        guard !images.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let frame = screen.frame
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // Droppy's notch window is at level 100. Below it the icons vanish
        // under the closed notch; one above it they land on the open shelf.
        switch notchEnd {
        case .closedNotch: panel.level = .statusBar
        case .shelfStack: panel.level = .popUpMenu
        }
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        panel.contentView = view
        panel.orderFrontRegardless()

        // Into the panel's own coordinates; a start point on another display
        // is pulled to the edge of this one.
        func local(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: min(max(p.x, frame.minX + 24), frame.maxX - 24) - frame.minX,
                y: min(max(p.y, frame.minY + 24), frame.maxY) - frame.minY
            )
        }
        let ground = local(point)
        let top = local(notch)
        let (from, to) = direction == .intoNotch ? (ground, top) : (top, ground)

        let iconSide: CGFloat = 64
        let notchScale: CGFloat
        let fadesAtNotch: Bool
        switch notchEnd {
        case .closedNotch: notchScale = 0.18; fadesAtNotch = true
        case .shelfStack(let side): notchScale = max(0.2, side / iconSide); fadesAtNotch = false
        }
        let duration: CFTimeInterval = direction == .intoNotch ? 0.58 : 0.62
        let stagger: CFTimeInterval = 0.055
        let now = CACurrentMediaTime()
        let shown = Array(images.suffix(3))

        for (index, image) in shown.enumerated() {
            let spread = CGFloat(index) - CGFloat(shown.count - 1) / 2
            let layer = CALayer()
            layer.bounds = CGRect(x: 0, y: 0, width: iconSide, height: iconSide)
            layer.contents = image
            layer.contentsGravity = .resizeAspect
            layer.contentsScale = screen.backingScaleFactor
            layer.position = to
            layer.opacity = 0
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 0.35
            layer.shadowRadius = 8
            layer.shadowOffset = CGSize(width: 0, height: -3)
            view.layer?.addSublayer(layer)

            // A curve that rises out of the window and bends into the notch,
            // or leaves the notch sideways and drops into the window. The
            // icons fan out a little so a stack reads as several files.
            let start = CGPoint(x: from.x + spread * 10, y: from.y - abs(spread) * 4)
            let control: CGPoint
            switch direction {
            case .intoNotch:
                control = CGPoint(x: from.x + (to.x - from.x) * 0.12 + spread * 26, y: to.y - 30)
            case .outOfNotch:
                control = CGPoint(x: to.x - (to.x - from.x) * 0.12 + spread * 26, y: from.y - 30)
            }
            let end = direction == .intoNotch ? to : CGPoint(x: to.x + spread * 14, y: to.y)
            let path = CGMutablePath()
            path.move(to: start)
            path.addQuadCurve(to: end, control: control)

            let position = CAKeyframeAnimation(keyPath: "position")
            position.path = path
            position.timingFunction = CAMediaTimingFunction(
                controlPoints: direction == .intoNotch ? 0.55 : 0.2,
                direction == .intoNotch ? 0.0 : 0.7,
                direction == .intoNotch ? 0.85 : 0.35,
                direction == .intoNotch ? 0.6 : 1.0
            )

            let scale = CAKeyframeAnimation(keyPath: "transform.scale")
            let opacity = CAKeyframeAnimation(keyPath: "opacity")
            switch direction {
            case .intoNotch:
                scale.values = [1.0, 1.14, notchScale]
                scale.keyTimes = [0, 0.16, 1]
                opacity.values = [0, 1, 1, 0]
                // Onto the stack the icons stay solid until they are there.
                opacity.keyTimes = [0, 0.06, fadesAtNotch ? 0.82 : 0.96, 1]
            case .outOfNotch:
                scale.values = [notchScale, 1.08, 1.0, 0.92]
                scale.keyTimes = [0, 0.78, 0.88, 1]
                opacity.values = [0, 1, 1, 0]
                opacity.keyTimes = [0, fadesAtNotch ? 0.14 : 0.03, 0.84, 1]
            }

            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = direction == .intoNotch ? 0 : spread * 0.25
            rotation.toValue = direction == .intoNotch ? spread * 0.25 : 0

            let group = CAAnimationGroup()
            group.animations = [position, scale, opacity, rotation]
            group.duration = duration
            group.beginTime = now + stagger * CFTimeInterval(index)
            group.fillMode = .both
            group.isRemovedOnCompletion = false
            layer.add(group, forKey: "flight")
        }

        panels.append(panel)
        let total = duration + stagger * CFTimeInterval(shown.count) + 0.1
        DispatchQueue.main.asyncAfter(deadline: .now() + total) { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let panel else { return }
                panel.orderOut(nil)
                panel.contentView = nil
                self?.panels.removeAll { $0 === panel }
            }
        }
    }

    /// Takes down any flight still on screen.
    func cancelAll() {
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panels.removeAll()
    }
}
