//
//  FileStack.swift
//  Toolbelt
//
//  The stack of cut files, and the AppKit drag source that carries every file
//  in it out of the shelf at once (SwiftUI's own drag carries one item).
//

import AppKit
import DroppyKit
import SwiftUI

/// Up to three file icons fanned into a little pile, with a count badge.
struct FileStackView: View {
    let icons: [NSImage]
    /// The number on the badge; 0 hides it.
    let count: Int
    let side: CGFloat

    private static let angles: [Double] = [-10, 7, 0]
    private static let offsets: [CGSize] = [
        CGSize(width: -0.14, height: 0.05),
        CGSize(width: 0.12, height: -0.03),
        .zero,
    ]

    var body: some View {
        let shown = Array(icons.suffix(3))
        let start = 3 - shown.count
        ZStack {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, icon in
                let slot = start + index
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: side, height: side)
                    .rotationEffect(.degrees(shown.count == 1 ? 0 : Self.angles[slot]))
                    .offset(
                        x: shown.count == 1 ? 0 : Self.offsets[slot].width * side,
                        y: shown.count == 1 ? 0 : Self.offsets[slot].height * side
                    )
                    .shadow(color: .black.opacity(0.35), radius: side * 0.05, y: side * 0.03)
            }
        }
        .frame(width: side * 1.3, height: side)
        .overlay(alignment: .topTrailing) {
            if count > 1 {
                Text(verbatim: "\(count)")
                    .font(.system(size: max(9, side * 0.22), weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor))
                    .offset(x: 4, y: -4)
            }
        }
    }
}

/// A transparent view that starts a drag of every URL in `urls`.
struct FileDragSource: NSViewRepresentable {
    let urls: [URL]
    /// Told which view the stack is, so flights can land on it.
    weak var droplet: ToolbeltDroplet?
    let onClick: () -> Void
    let onEnded: (NSDragOperation) -> Void

    func makeNSView(context: Context) -> FileDragSourceView {
        let view = FileDragSourceView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: FileDragSourceView, context: Context) {
        view.urls = urls
        view.onClick = onClick
        view.onEnded = onEnded
        droplet?.stackAnchor = view
    }
}

final class FileDragSourceView: NSView, NSDraggingSource {
    var urls: [URL] = []
    var onClick: () -> Void = {}
    var onEnded: (NSDragOperation) -> Void = { _ in }
    private var mouseDown: NSEvent?
    private var isDragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDown = event
    }

    override func mouseUp(with event: NSEvent) {
        let clicked = mouseDown != nil && bounds.contains(convert(event.locationInWindow, from: nil))
        mouseDown = nil
        if clicked { onClick() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDown, !isDragging, !urls.isEmpty else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard dx * dx + dy * dy > 9 else { return }

        let origin = convert(down.locationInWindow, from: nil)
        let side: CGFloat = 48
        let items = urls.enumerated().map { index, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: side, height: side)
            let shift = CGFloat(min(index, 4)) * 4
            item.setDraggingFrame(
                NSRect(x: origin.x - side / 2 + shift, y: origin.y - side / 2 - shift, width: side, height: side),
                contents: icon
            )
            return item
        }
        isDragging = true
        let session = beginDraggingSession(with: items, event: down, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
        mouseDown = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Cut means move; a drop on another volume, or into an app that only
        // takes copies, may still copy.
        context == .outsideApplication ? [.move, .copy, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        onEnded(operation)
    }
}
