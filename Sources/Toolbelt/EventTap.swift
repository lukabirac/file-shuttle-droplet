//
//  EventTap.swift
//  Toolbelt
//
//  A keyboard event tap on a thread and run loop of its own, the shape
//  DroppyKit's Good Citizen guide gives for one: never on the main run loop,
//  re-enabled when macOS switches it off, and stoppable from deactivate().
//

import CoreGraphics
import Foundation

/// What a tap's handler decides for one event.
enum TapVerdict {
    /// Let the event through, as it is or as the handler changed it.
    case pass
    /// Drop the event: nothing downstream sees it.
    case swallow
}

final class EventTap: @unchecked Sendable {
    typealias Handler = @Sendable (CGEventType, CGEvent) -> TapVerdict

    private let lock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var isStopped = false

    private let name: String
    private let locations: [CGEventTapLocation]
    private let mask: CGEventMask
    private let handler: Handler
    private let onStart: @Sendable (Bool) -> Void

    /// - Parameters:
    ///   - locations: Where to put the tap, in order of preference. The first
    ///     one macOS accepts wins.
    ///   - handler: Runs on the tap's thread for every event. Keep it short.
    ///   - onStart: Told on the tap's thread whether the tap could be created.
    init(
        name: String,
        locations: [CGEventTapLocation],
        mask: CGEventMask,
        handler: @escaping Handler,
        onStart: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        self.name = name
        self.locations = locations
        self.mask = mask
        self.handler = handler
        self.onStart = onStart
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func run() {
        var created: CFMachPort?
        for location in locations {
            created = CGEvent.tapCreate(
                tap: location,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: toolbeltTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            )
            if created != nil { break }
        }
        guard let tap = created,
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        else {
            onStart(false)
            return
        }

        lock.lock()
        guard !isStopped else {
            lock.unlock()
            CFMachPortInvalidate(tap)
            return
        }
        self.tap = tap
        self.source = source
        runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        lock.unlock()

        onStart(true)
        CFRunLoopRun() // Returns once stop() has stopped the run loop.
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            if let tap, !isStopped { CGEvent.tapEnable(tap: tap, enable: true) }
            lock.unlock()
            return Unmanaged.passUnretained(event)
        }
        switch handler(type, event) {
        case .pass: return Unmanaged.passUnretained(event)
        case .swallow: return nil
        }
    }

    /// Safe before, during and after start(), and more than once.
    func stop() {
        lock.lock()
        isStopped = true
        let tap = self.tap, source = self.source, runLoop = self.runLoop
        self.tap = nil
        self.source = nil
        self.runLoop = nil
        lock.unlock()

        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopSourceInvalidate(source) }
        if let tap { CFMachPortInvalidate(tap) }
        if let runLoop { CFRunLoopStop(runLoop) }
    }
}

private func toolbeltTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    info: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    return Unmanaged<EventTap>.fromOpaque(info).takeUnretainedValue().handle(type, event)
}

/// The tap thread's view of the droplet, behind one lock.
///
/// The tap decides synchronously on its own thread, so everything they
/// need to know lives here rather than on the main actor.
final class TapState: @unchecked Sendable {
    struct Snapshot {
        var finderPID: pid_t
        var cutEnabled: Bool
        var cutChangeCount: Int?
        var cutGeneration: UInt64
    }

    private let lock = NSLock()
    private var finderPID: pid_t = 0
    private var cutEnabled = false
    private var cutChangeCount: Int?
    private var cutGeneration: UInt64 = 0
    private var rewrittenKeyCodes: Set<Int64> = []

    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(finderPID: finderPID, cutEnabled: cutEnabled, cutChangeCount: cutChangeCount,
                        cutGeneration: cutGeneration)
    }

    func setFinderPID(_ pid: pid_t) {
        lock.lock(); finderPID = pid; lock.unlock()
    }

    func setCutEnabled(_ enabled: Bool) {
        lock.lock(); cutEnabled = enabled; lock.unlock()
    }

    /// Accepts a capture only if Escape has not cancelled it since ⌘X.
    func stageCut(changeCount: Int, generation: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard cutEnabled, generation == cutGeneration else { return false }
        cutChangeCount = changeCount
        return true
    }

    func clearCut() {
        lock.lock(); cutChangeCount = nil; lock.unlock()
    }

    /// Invalidate both a staged cut and a capture still reading the clipboard.
    func cancelCut() {
        lock.lock()
        cutGeneration &+= 1
        cutChangeCount = nil
        lock.unlock()
    }

    /// Clears the cut if it is still the one on the pasteboard. True when the
    /// paste should become a move.
    func takeCut(currentChangeCount: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let count = cutChangeCount, count == currentChangeCount else { return false }
        cutChangeCount = nil
        return true
    }

    func markRewritten(_ keyCode: Int64) {
        lock.lock(); rewrittenKeyCodes.insert(keyCode); lock.unlock()
    }

    func consumeRewritten(_ keyCode: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return rewrittenKeyCodes.remove(keyCode) != nil
    }

}

/// Key codes and characters the Finder tap looks at.
enum Keys {
    static let escape: Int64 = 53
    static let ansiC: Int64 = 8
    static let ansiX: Int64 = 7
    static let ansiV: Int64 = 9

    /// The letter this ⌘-key event stands for, lowercased, falling back to
    /// the ANSI position for layouts without Latin letters.
    ///
    /// Read straight from the CGEvent. `NSEvent.characters` and
    /// `charactersIgnoringModifiers` must never be called here: they go
    /// through the Text Input system, which asserts the main queue, and on a
    /// tap's thread that assert takes the whole host app down.
    static func baseCharacter(of event: CGEvent) -> Character? {
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 4)
        // On a copy: asking the event itself for its string fixes that
        // string in place, and a key code rewritten afterwards no longer
        // changes what the key means downstream.
        (event.copy() ?? event).keyboardGetUnicodeString(
            maxStringLength: 4, actualStringLength: &length, unicodeString: &buffer
        )
        if length == 1, let scalar = Unicode.Scalar(buffer[0]), scalar.isASCII {
            let character = Character(scalar)
            if character.isLetter { return Character(character.lowercased()) }
        }
        switch event.getIntegerValueField(.keyboardEventKeycode) {
        case ansiX: return "x"
        case ansiV: return "v"
        case ansiC: return "c"
        default: return nil
        }
    }

    /// Turns the event into the C key, keeping its modifiers.
    ///
    /// Only the key code changes. The window server derives the characters
    /// from it further down; setting the string by hand pins the event's
    /// characters and Finder no longer recognises ⌘C (tested on macOS 27).
    static func rewriteToC(_ event: CGEvent) {
        event.setIntegerValueField(.keyboardEventKeycode, value: ansiC)
    }

    static func mask(_ types: [CGEventType]) -> CGEventMask {
        types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    }
}
