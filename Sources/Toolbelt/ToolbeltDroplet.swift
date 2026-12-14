//
//  ToolbeltDroplet.swift
//  Toolbelt
//
//  Cut and paste for Finder. ⌘X in Finder copies the selection (the tap
//    turns it into ⌘C on its way in) and the files fly into the notch, where
//    they sit as a stack. ⌘V in another Finder folder becomes ⌥⌘V, Finder's
//    own Move Item Here, and the files fly back out. The stack can also be
//    dragged out of the shelf.
//

import AppKit
import ApplicationServices
import Combine
import DroppyKit
import SwiftUI

/// The class Droppy's loader instantiates, named in the bundle's
/// `NSPrincipalClass`. Keep it empty: it runs before the host is ready.
@objc(ToolbeltPrincipal)
public final class ToolbeltPrincipal: NSObject, DropletPrincipal {
    public override init() { super.init() }

    @MainActor public func makeDroplet() -> AnyObject { ToolbeltDroplet() }
}

@MainActor
public final class ToolbeltDroplet: NSObject, ObservableObject, Droplet {
    public nonisolated static let id: DropletID = "toolbelt"

    static let cutWidgetID: ShelfWidgetID = "cut"
    private(set) var host: DropletHost?

    // MARK: Cut state

    /// The files waiting in the notch, in Finder's order.
    @Published private(set) var cutFiles: [URL] = []
    /// Their icons, top of the stack last.
    @Published private(set) var cutIcons: [NSImage] = []
    @Published private(set) var showsCutContents = false
    private(set) var cutSourceFolder: URL?
    private(set) var cutSourceIcon: NSImage?
    /// False while the icons are still flying to the open shelf, so the
    /// stack there appears as they land rather than before them.
    @Published private(set) var cutLanded = true
    private var cutChangeCount: Int?
    private var captureTask: Task<Void, Never>?
    private var cutWatch: Timer?
    private var landingTask: Task<Void, Never>?
    /// The shelf is open for the cut and held open until the cut ends or the
    /// user closes it.
    private var holdsShelfForCut = false
    private var sawShelfOpenForCut = false
    /// The stack view on the open shelf, for where a flight lands and starts.
    weak var stackAnchor: NSView?

    /// Why a tap could not run, for the settings pane and the widgets.
    @Published private(set) var tapProblem: String?

    // MARK: Plumbing

    let tapState = TapState()
    private var cutTap: EventTap?
    private let overlay = FlightOverlay()
    private let activitySubject = CurrentValueSubject<LiveActivityState?, Never>(nil)
    private var cancellables: Set<AnyCancellable> = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    // MARK: Lifecycle

    public func activate(host: DropletHost) throws {
        self.host = host

        host.preferences.didChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.objectWillChange.send()
                self.applyCutPreference()
            }
            .store(in: &cancellables)

        host.shelf.didChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.shelfChanged() }
            .store(in: &cancellables)

        let workspace = NSWorkspace.shared.notificationCenter
        let activation = workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            let pid = app?.processIdentifier ?? 0
            MainActor.assumeIsolated { self?.frontmostChanged(bundleID: bundleID, pid: pid) }
        }
        observers.append((workspace, activation))
        let front = NSWorkspace.shared.frontmostApplication
        frontmostChanged(bundleID: front?.bundleIdentifier, pid: front?.processIdentifier ?? 0)

        applyCutPreference()
        host.log.info("File Shuttle activated")
    }

    public func deactivate() {
        cutTap?.stop()
        cutTap = nil
        captureTask?.cancel()
        captureTask = nil
        clearCut()
        overlay.cancelAll()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        cancellables.removeAll()
        activitySubject.send(nil)
        host = nil
    }

    // MARK: Preferences

    var cutPasteEnabled: Bool {
        host?.preferences.value(forKey: "cutPasteEnabled", default: true) ?? true
    }

    /// Whether a cut opens the shelf on the stack and holds it open.
    var opensShelfOnCut: Bool {
        host?.preferences.value(forKey: "opensShelfOnCut", default: true) ?? true
    }

    var flightEnabled: Bool {
        host?.preferences.value(forKey: "flightEnabled", default: true) ?? true
    }

    func binding<Value: Codable>(_ key: String, default value: Value) -> Binding<Value> {
        Binding(
            get: { self.host?.preferences.value(forKey: key, default: value) ?? value },
            set: { self.host?.preferences.setValue($0, forKey: key) }
        )
    }

    var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    func requestAccessibility() {
        guard let host else { return }
        Task { @MainActor in
            _ = await host.permissions.request(.accessibility)
            self.tapProblem = nil
            self.applyCutPreference()
            self.objectWillChange.send()
        }
    }

    func openAccessibilitySettings() {
        host?.permissions.openSystemSettings(for: .accessibility)
    }

    // MARK: - Cut and paste

    private func frontmostChanged(bundleID: String?, pid: pid_t) {
        tapState.setFinderPID(bundleID == FinderProbe.bundleIdentifier ? pid : 0)
    }

    /// Starts or stops the Finder tap to match the setting.
    private func applyCutPreference() {
        let enabled = cutPasteEnabled
        tapState.setCutEnabled(enabled)
        if !enabled {
            cutTap?.stop()
            cutTap = nil
            cancelCut()
            return
        }
        guard cutTap == nil else { return }
        guard isAccessibilityTrusted else {
            tapProblem = "Droppy needs Accessibility access for cut and paste in Finder."
            return
        }

        let state = tapState
        let tap = EventTap(
            name: "File Shuttle Finder keys",
            locations: [.cgSessionEventTap],
            mask: Keys.mask([.keyDown, .keyUp]),
            handler: { [weak self] type, event in
                FinderKeys.handle(
                    type, event, state: state,
                    onCut: { changeCountBefore, generation, origin in
                        DispatchQueue.main.async {
                            self?.captureCut(after: changeCountBefore, generation: generation, origin: origin)
                        }
                    },
                    onPaste: { destination in
                        DispatchQueue.main.async { self?.didMoveCut(to: destination) }
                    },
                    onCancel: {
                        DispatchQueue.main.async { self?.cancelCut() }
                    }
                )
            },
            onStart: { [weak self] started in
                guard !started else { return }
                Task { @MainActor in
                    self?.cutTap = nil
                    self?.tapProblem = "macOS refused the keyboard tap. Check Droppy under Privacy & Security, Accessibility."
                }
            }
        )
        cutTap = tap
        tap.start()
    }

    /// Waits for Finder to put the selection on the pasteboard, then takes it
    /// as the cut.
    private func captureCut(after changeCountBefore: Int, generation: UInt64, origin: CGPoint) {
        guard host != nil, cutPasteEnabled else { return }
        captureTask?.cancel()
        captureTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { self.captureTask = nil }
            }
            let pasteboard = NSPasteboard.general
            for _ in 0..<50 where pasteboard.changeCount == changeCountBefore {
                try? await Task.sleep(for: .milliseconds(20))
                if Task.isCancelled { return }
            }
            let changeCount = pasteboard.changeCount
            guard changeCount != changeCountBefore else { return }
            let urls = (pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL]) ?? []
            guard !urls.isEmpty, pasteboard.changeCount == changeCount,
                  self.tapState.stageCut(changeCount: changeCount, generation: generation) else { return }
            self.setCut(urls, changeCount: changeCount, flyingFrom: origin)
        }
    }

    private func setCut(_ urls: [URL], changeCount: Int, flyingFrom origin: CGPoint) {
        let wasShowingContents = showsCutContents
        showsCutContents = false
        let source = urls.first?.deletingLastPathComponent()
        cutSourceFolder = source.flatMap { folder in
            urls.allSatisfy { $0.deletingLastPathComponent() == folder } ? folder : nil
        }
        cutSourceIcon = cutSourceFolder.map { NSWorkspace.shared.icon(forFile: $0.path) }
        cutFiles = urls
        cutIcons = urls.suffix(3).map { url in
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 128, height: 128)
            return icon
        }
        cutChangeCount = changeCount
        if wasShowingContents { host?.shelf.invalidateLayout(for: Self.cutWidgetID) }
        startCutWatch()
        host?.feedback.play(.drop)
        host?.log.info("Cut \(urls.count) item(s)")

        let openedShelf = opensShelfOnCut && openShelfForCut()
        landingTask?.cancel()
        guard flightEnabled, let target = notchTarget() else {
            cutLanded = true
            publishActivity()
            return
        }

        if openedShelf {
            // The stack waits for its files: it shows as they land.
            cutLanded = false
            let icons = cutIcons
            landingTask = Task { @MainActor [weak self] in
                // Give the shelf a moment to mount the widget, so the flight
                // can aim at the stack itself.
                try? await Task.sleep(for: .milliseconds(140))
                guard let self, !Task.isCancelled else { return }
                let landing = self.stackLanding(fallback: target)
                self.overlay.fly(
                    icons, between: Self.cocoaPoint(origin), and: landing.point,
                    direction: .intoNotch, notchEnd: .shelfStack(side: landing.side), on: target.screen
                )
                let flight = FlightOverlay.duration(.intoNotch, count: icons.count)
                try? await Task.sleep(for: .milliseconds(Int(flight * 1000) - 60))
                guard !Task.isCancelled else { return }
                self.cutLanded = true
                self.publishActivity()
            }
        } else {
            cutLanded = true
            overlay.fly(cutIcons, between: Self.cocoaPoint(origin), and: target.point, direction: .intoNotch, on: target.screen)
            // The row unfolds as the icons arrive.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                MainActor.assumeIsolated { self?.publishActivity() }
            }
        }
    }

    private func didMoveCut(to destination: CGPoint) {
        let icons = cutIcons
        let count = cutFiles.count
        // From the stack while the shelf shows it, else from the closed notch.
        let target = notchTarget()
        let landing = stackAnchorFrame().map { (point: CGPoint(x: $0.midX, y: $0.midY), side: min($0.width, $0.height)) }
        clearCut()
        host?.feedback.play(.success)
        if flightEnabled, let target {
            if let landing {
                overlay.fly(
                    icons, between: Self.cocoaPoint(destination), and: landing.point,
                    direction: .outOfNotch, notchEnd: .shelfStack(side: landing.side), on: target.screen
                )
            } else {
                overlay.fly(icons, between: Self.cocoaPoint(destination), and: target.point, direction: .outOfNotch, on: target.screen)
            }
        }
        host?.log.info("Moved \(count) item(s)")
    }

    // MARK: The shelf, open for a cut

    /// Opens the shelf on the File Shuttle widget and asks it to stay open.
    private func openShelfForCut() -> Bool {
        guard let host else { return false }
        guard host.shelf.open(revealing: Self.cutWidgetID) else { return false }
        holdsShelfForCut = true
        sawShelfOpenForCut = host.shelf.isExpanded
        // Counts once the widget is on the shelf; asked again in shelfChanged().
        host.shelf.setHoldsOpen(true)
        return true
    }

    /// Lets the shelf go: the cut ended, or the user closed the shelf.
    private func releaseShelf(closing: Bool) {
        guard holdsShelfForCut else { return }
        holdsShelfForCut = false
        sawShelfOpenForCut = false
        host?.shelf.setHoldsOpen(false)
        if closing { host?.shelf.close() }
    }

    private func shelfChanged() {
        guard holdsShelfForCut, let host else { return }
        if host.shelf.isExpanded {
            sawShelfOpenForCut = true
            host.shelf.setHoldsOpen(true)
        } else if sawShelfOpenForCut {
            // The user dismissed the notch. The files stay cut: the row
            // beside the notch shows them, and ⌘V still moves them.
            releaseShelf(closing: false)
            if !cutLanded { cutLanded = true }
            publishActivity()
        }
    }

    /// The stack's frame on screen (Cocoa coordinates) while the shelf shows it.
    private func stackAnchorFrame() -> CGRect? {
        guard host?.shelf.isExpanded == true,
              let view = stackAnchor, let window = view.window, window.isVisible else { return nil }
        let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
        guard frame.width > 4, frame.height > 4 else { return nil }
        return frame
    }

    /// Where a flight into the open shelf lands: the stack when the shelf
    /// has mounted it, else a spot under the notch where it will be.
    private func stackLanding(fallback target: (point: CGPoint, screen: NSScreen)) -> (point: CGPoint, side: CGFloat) {
        if let frame = stackAnchorFrame() {
            return (CGPoint(x: frame.midX, y: frame.midY), min(frame.width, frame.height))
        }
        return (CGPoint(x: target.point.x - 140, y: target.point.y - 78), 52)
    }

    private func cancelCut() {
        guard captureTask != nil || !cutFiles.isEmpty else { return }
        captureTask?.cancel()
        captureTask = nil
        clearCut()
        overlay.cancelAll()
    }

    /// Empties the stack. The files stay where they are.
    func clearCut() {
        let wasShowingContents = showsCutContents
        showsCutContents = false
        cutSourceFolder = nil
        cutSourceIcon = nil
        landingTask?.cancel()
        landingTask = nil
        cutLanded = true
        releaseShelf(closing: true)
        cutWatch?.invalidate()
        cutWatch = nil
        cutChangeCount = nil
        tapState.clearCut()
        if !cutFiles.isEmpty {
            cutFiles = []
            cutIcons = []
        }
        if wasShowingContents { host?.shelf.invalidateLayout(for: Self.cutWidgetID) }
        publishActivity()
    }

    /// While files are cut: give up the stack once something else is copied
    /// or once the files have gone from where they were (dragged out of the
    /// shelf, moved some other way).
    private func startCutWatch() {
        cutWatch?.invalidate()
        cutWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let expected = self.cutChangeCount else { return }
                if NSPasteboard.general.changeCount != expected {
                    self.clearCut()
                    return
                }
                let files = self.cutFiles
                if !files.isEmpty, files.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) {
                    self.clearCut()
                }
            }
        }
    }

    /// Called when a drag out of the shelf ends.
    func cutDragEnded(_ operation: NSDragOperation) {
        guard operation.contains(.move) || operation.contains(.generic) else { return }
        // Finder finishes a move a moment after the drop; the watch confirms it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.cutFiles.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) {
                    self.clearCut()
                    self.host?.feedback.play(.success)
                }
            }
        }
    }

    var cutSummary: String {
        switch cutFiles.count {
        case 0: return "Nothing cut"
        case 1: return cutFiles[0].lastPathComponent
        default: return "\(cutFiles.count) items"
        }
    }

    func toggleCutContents() {
        guard cutLanded, !cutFiles.isEmpty else { return }
        showsCutContents.toggle()
        host?.shelf.invalidateLayout(for: Self.cutWidgetID)
    }

    // MARK: - Live activity

    var liveActivityPublisher: AnyPublisher<LiveActivityState?, Never> {
        activitySubject.eraseToAnyPublisher()
    }

    /// Publishes the stack while files are cut.
    func publishActivity() {
        if !cutFiles.isEmpty {
            let count = cutFiles.count
            activitySubject.send(
                LiveActivityState(
                    priority: .status,
                    accessibilityTitle: count == 1 ? "1 item cut" : "\(count) items cut",
                    joinsPersistentActivitySet: true,
                    compactPresentation: CompactLiveActivityPresentationMetadata(
                        id: "cut-\(count)",
                        accessibilityLabel: "File Shuttle",
                        accessibilityValue: "\(count)"
                    ),
                    expandedWidgetID: Self.cutWidgetID.rawValue
                )
            )
        } else {
            activitySubject.send(nil)
        }
    }

    // MARK: - Geometry

    /// The notch's middle in Cocoa coordinates, on the display Droppy draws it.
    private func notchTarget() -> (point: CGPoint, screen: NSScreen)? {
        guard let geometry = host?.environment.notchGeometry else { return nil }
        let screen = NSScreen.screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == geometry.displayID
        } ?? NSScreen.screens.first
        guard let screen else { return nil }
        let height = max(geometry.closedHeight, 24)
        let point = CGPoint(
            x: screen.frame.midX,
            y: screen.frame.maxY - geometry.cutoutTopInset - height / 2
        )
        return (point, screen)
    }

    /// Global top-left coordinates (Quartz, Accessibility) into Cocoa's.
    private static func cocoaPoint(_ point: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: point.x, y: primaryHeight - point.y)
    }
}
