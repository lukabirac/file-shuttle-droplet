//
//  FinderProbe.swift
//  Toolbelt
//
//  Small Accessibility questions to Finder, asked from the cut-and-paste tap's
//  thread. Every call goes to Finder's own application element (never the
//  system-wide one, never Droppy's) with a short timeout, so a busy Finder
//  costs the keystroke at most a fraction of a second.
//

import ApplicationServices
import CoreGraphics
import Foundation

enum FinderProbe {
    static let bundleIdentifier = "com.apple.finder"

    private static let textRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField",
    ]

    private static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        return app
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let raw = value(element, attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        (value(element, attribute) as? [AXUIElement]) ?? []
    }

    /// The element's frame in global coordinates, origin at the top left of
    /// the primary display.
    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue = value(element, kAXPositionAttribute as String),
              let sizeValue = value(element, kAXSizeAttribute as String),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        guard size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// Whether the keyboard focus in Finder is in a text field: renaming a
    /// file, the search field, Go to Folder. ⌘X and ⌘V belong to the text
    /// there, so the tap leaves them alone.
    static func isEditingText(pid: pid_t) -> Bool {
        guard let focused = element(application(pid), kAXFocusedUIElementAttribute as String) else { return false }
        let role = value(focused, kAXRoleAttribute as String) as? String ?? ""
        let subrole = value(focused, kAXSubroleAttribute as String) as? String ?? ""
        return textRoles.contains(role) || textRoles.contains(subrole)
    }

    /// Where the selected items are on screen, in global top-left
    /// coordinates: the middle of the selection when Finder will say, else
    /// the pointer when it is over Finder's front window, else that window's
    /// middle.
    static func selectionPoint(pid: pid_t, pointer: CGPoint) -> CGPoint {
        let app = application(pid)
        let windowFrame = element(app, kAXFocusedWindowAttribute as String).flatMap(frame(of:))

        if let focused = element(app, kAXFocusedUIElementAttribute as String) {
            var rects: [CGRect] = []
            // List and column views select rows: the first cell holds the
            // icon and the name, which is where the eye is.
            for row in elements(focused, kAXSelectedRowsAttribute as String).prefix(6) {
                let cell = elements(row, kAXChildrenAttribute as String).first
                if let rect = cell.flatMap(frame(of:)) ?? frame(of: row) { rects.append(rect) }
            }
            // Icon and gallery views, and the desktop, select children.
            if rects.isEmpty {
                for item in elements(focused, kAXSelectedChildrenAttribute as String).prefix(6) {
                    if let rect = frame(of: item) { rects.append(rect) }
                }
            }
            if let first = rects.first {
                let union = rects.dropFirst().reduce(first) { $0.union($1) }
                if windowFrame.map({ $0.intersects(union) }) ?? true {
                    return CGPoint(x: union.midX, y: union.midY)
                }
            }
        }
        return landingPoint(windowFrame: windowFrame, pointer: pointer)
    }

    /// Where pasted files land: the pointer when it is over Finder's front
    /// window, else that window's middle.
    static func pastePoint(pid: pid_t, pointer: CGPoint) -> CGPoint {
        let windowFrame = element(application(pid), kAXFocusedWindowAttribute as String).flatMap(frame(of:))
        return landingPoint(windowFrame: windowFrame, pointer: pointer)
    }

    private static func landingPoint(windowFrame: CGRect?, pointer: CGPoint) -> CGPoint {
        guard let windowFrame else { return pointer }
        if windowFrame.contains(pointer) { return pointer }
        return CGPoint(x: windowFrame.midX, y: windowFrame.midY)
    }
}
