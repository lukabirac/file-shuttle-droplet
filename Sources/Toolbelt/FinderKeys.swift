//
//  FinderKeys.swift
//  Toolbelt
//
//  What the Finder tap does with one key, on the tap's thread. Kept free of
//  DroppyKit so the same code can be exercised outside Droppy.
//

import AppKit
import CoreGraphics

enum FinderKeys {
    /// - Parameters:
    ///   - onCut: Called after ⌘X went in as ⌘C, with the pasteboard's change
    ///     count from before it, the cut generation and the selection point.
    ///   - onPaste: Called after ⌘V went in as ⌥⌘V, with where the files land.
    static func handle(
        _ type: CGEventType,
        _ event: CGEvent,
        state: TapState,
        onCut: @Sendable (Int, UInt64, CGPoint) -> Void,
        onPaste: @Sendable (CGPoint) -> Void,
        onCancel: @Sendable () -> Void
    ) -> TapVerdict {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        if type == .keyUp {
            // The release of an X that went in as C goes in as C too.
            if state.consumeRewritten(keyCode) { Keys.rewriteToC(event) }
            return .pass
        }
        guard type == .keyDown else { return .pass }

        let snapshot = state.snapshot()
        guard snapshot.cutEnabled, snapshot.finderPID != 0 else { return .pass }
        let modifiers = event.flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if keyCode == Keys.escape, modifiers.isEmpty, !isRepeat {
            // Disarm the move before the next key, even if the shelf is
            // still waiting for the main thread to close it.
            state.cancelCut()
            onCancel()
            return .pass
        }
        guard modifiers == .maskCommand else { return .pass }
        guard let character = Keys.baseCharacter(of: event), character == "x" || character == "v" else { return .pass }
        let pid = snapshot.finderPID
        let pointer = event.location

        if character == "x" {
            guard !FinderProbe.isEditingText(pid: pid) else { return .pass }
            // Holding ⌘X would only beep in Finder; the first press counts.
            if isRepeat { return .swallow }
            // No answer from the main thread in time: leave the key alone.
            guard let changeCountBefore = pasteboardChangeCount() else { return .pass }
            let origin = FinderProbe.selectionPoint(pid: pid, pointer: pointer)
            Keys.rewriteToC(event)
            state.markRewritten(keyCode)
            onCut(changeCountBefore, snapshot.cutGeneration, origin)
            return .pass
        }

        // ⌘V: a move only while the cut files are still what the pasteboard
        // holds; anything copied since makes it a plain paste again.
        guard snapshot.cutChangeCount != nil, !isRepeat else { return .pass }
        guard !FinderProbe.isEditingText(pid: pid) else { return .pass }
        guard let changeCount = pasteboardChangeCount(),
              state.takeCut(currentChangeCount: changeCount) else { return .pass }
        event.flags.insert(.maskAlternate)
        onPaste(FinderProbe.pastePoint(pid: pid, pointer: pointer))
        return .pass
    }

    /// The general pasteboard's change count, read on the main thread.
    ///
    /// The tap's thread touches no AppKit object itself: inside a host app
    /// some AppKit calls assert the main queue. The wait is bounded, so a
    /// busy main thread costs a keystroke 150 ms at the very most and then
    /// the key goes through untouched.
    private static func pasteboardChangeCount() -> Int? {
        let result = ChangeCountBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            result.set(NSPasteboard.general.changeCount)
            done.signal()
        }
        guard done.wait(timeout: .now() + 0.15) == .success else { return nil }
        return result.get()
    }
}

private final class ChangeCountBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int?
    func set(_ newValue: Int) { lock.lock(); value = newValue; lock.unlock() }
    func get() -> Int? { lock.lock(); defer { lock.unlock() }; return value }
}
