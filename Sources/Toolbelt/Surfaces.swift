//
//  Surfaces.swift
//  Toolbelt
//
//  File Shuttle’s shelf widget, live activity and settings pane.
//

import AppKit
import Combine
import DroppyKit
import SwiftUI

// MARK: - Shelf widgets

private enum CutWidgetDimensions {
    static let listRowHeight: CGFloat = 32
    static let listSpacing = DroppySpacing.sm

    static func listHeight(for count: Int) -> CGFloat {
        CGFloat(min(count, 4)) * listRowHeight
    }
}

extension ToolbeltDroplet: ShelfWidgetCompositionProviding {
    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        let detailHeight = showsCutContents
            ? CutWidgetDimensions.listHeight(for: cutFiles.count) + CutWidgetDimensions.listSpacing
            : 0
        return [
            ShelfWidgetDescriptor(
                id: Self.cutWidgetID,
                title: "File Shuttle",
                systemImage: "scissors",
                layoutTraits: ShelfWidgetLayoutTraits(
                    single: ShelfWidgetModeSize(width: 400, contentHeight: 124 + detailHeight),
                    split: ShelfWidgetModeSize(width: 210, contentHeight: 88 + detailHeight),
                    header: .standard
                ),
                searchKeywords: ["cut", "paste", "move", "finder", "files"]
            )
        ]
    }

    public func makeWidgetContent(_ id: ShelfWidgetID, layout: ShelfWidgetLayout) -> AnyView {
        switch id {
        case Self.cutWidgetID: return AnyView(CutWidget(droplet: self))
        default: return AnyView(EmptyView())
        }
    }

    public func makeWidgetSettingsPopover(_ id: ShelfWidgetID) -> AnyView? { nil }
}

private struct CutWidget: View {
    @ObservedObject var droplet: ToolbeltDroplet

    var body: some View {
        DropletWidgetComposition {
            widget(compact: false)
        } split: {
            widget(compact: true)
        }
    }

    private func widget(compact: Bool) -> some View {
        ShelfWidgetScaffold("File Shuttle", systemImage: "scissors") {
            clearButton
        } content: {
            if droplet.cutFiles.isEmpty {
                empty(compact: compact)
            } else {
                VStack(alignment: .leading, spacing: CutWidgetDimensions.listSpacing) {
                    HStack(spacing: compact ? DroppySpacing.sm : DroppySpacing.md) {
                        draggableStack(side: compact ? 34 : 48)
                        detailsButton
                    }
                    if droplet.showsCutContents {
                        contents
                    }
                    if !compact {
                        HStack(spacing: DroppySpacing.md) {
                            shortcut("⌘V", label: "Move")
                            shortcut("Esc", label: "Cancel")
                        }
                    }
                }
            }
        }
    }

    private func empty(compact: Bool) -> some View {
        HStack(spacing: DroppySpacing.md) {
            Image(systemName: "tray")
                .font(.system(size: compact ? 15 : 20, weight: .medium))
                .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
                .frame(width: compact ? 32 : 42, height: compact ? 32 : 42)
                .background(AdaptiveColors.notchSurfaceCardFill, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("No files held")
                    .droppyWidgetText(.body)
                shortcut("⌘X", label: "Cut in Finder")
            }
            Spacer(minLength: 0)
        }
    }

    private var detailsButton: some View {
        Button {
            droplet.toggleCutContents()
        } label: {
            HStack(spacing: DroppySpacing.sm) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: droplet.cutSummary)
                        .droppyWidgetText(.body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    sourceFolder
                }
                Spacer(minLength: 0)
                Image(systemName: droplet.showsCutContents ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
            }
            .padding(.horizontal, DroppySpacing.sm)
            .padding(.vertical, 7)
            .background(
                droplet.showsCutContents ? AdaptiveColors.notchSurfaceCardHoverFill : AdaptiveColors.notchSurfaceCardFill,
                in: RoundedRectangle(cornerRadius: 10)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(!droplet.cutLanded)
        .accessibilityLabel("\(droplet.cutSummary), \(sourceName)")
        .accessibilityHint(droplet.showsCutContents ? "Hide held files" : "Show held files")
        .help(droplet.showsCutContents ? "Hide held files" : "Show held files")
    }

    private var sourceName: String {
        guard let folder = droplet.cutSourceFolder else { return "Multiple folders" }
        return FileManager.default.displayName(atPath: folder.path)
    }

    private var sourceFolder: some View {
        HStack(spacing: 4) {
            if let icon = droplet.cutSourceIcon {
                FinderItemIcon(icon: icon, fallback: "folder.fill", side: 15)
            } else {
                FinderItemIcon(icon: nil, fallback: "folder", side: 15)
            }
            Text(verbatim: sourceName)
                .droppyWidgetText(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var contents: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(droplet.cutFiles, id: \.self) { url in
                    CutFileRow(url: url, showsParent: droplet.cutSourceFolder == nil)
                        .frame(height: CutWidgetDimensions.listRowHeight)
                }
            }
        }
        .frame(height: CutWidgetDimensions.listHeight(for: droplet.cutFiles.count))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(AdaptiveColors.notchSurfaceCardFill)
                .frame(height: 1)
                .allowsHitTesting(false)
        }
    }

    private func shortcut(_ keys: String, label: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: keys)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(AdaptiveColors.notchSurfaceCardFill, in: RoundedRectangle(cornerRadius: 4))
            Text(label)
                .droppyWidgetText(.caption)
        }
    }

    @ViewBuilder
    private var clearButton: some View {
        if !droplet.cutFiles.isEmpty {
            Button("Clear", systemImage: "xmark") {
                droplet.clearCut()
            }
            .labelStyle(.iconOnly)
            .help("Cancel the cut (Esc in Finder)")
        }
    }

    private func draggableStack(side: CGFloat) -> some View {
        FileStackView(icons: droplet.cutIcons, count: droplet.cutFiles.count, side: side)
            .opacity(droplet.cutLanded ? 1 : 0)
            .scaleEffect(droplet.cutLanded ? 1 : 0.86)
            .animation(.spring(response: 0.28, dampingFraction: 0.62), value: droplet.cutLanded)
            .overlay {
                FileDragSource(
                    urls: droplet.cutFiles,
                    droplet: droplet,
                    onClick: { droplet.toggleCutContents() },
                    onEnded: { droplet.cutDragEnded($0) }
                )
                .allowsHitTesting(droplet.cutLanded)
            }
            .help("Click to see held files or drag the stack to a folder")
    }
}

private struct CutFileRow: View {
    let url: URL
    let showsParent: Bool
    @State private var icon: NSImage?

    var body: some View {
        HStack(spacing: DroppySpacing.sm) {
            FinderItemIcon(icon: icon, fallback: "doc", side: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: url.lastPathComponent)
                    .droppyWidgetText(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if showsParent {
                    Text(verbatim: FileManager.default.displayName(atPath: url.deletingLastPathComponent().path))
                        .droppyWidgetText(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .help(url.path)
        .accessibilityElement(children: .combine)
        .onAppear {
            if icon == nil { icon = NSWorkspace.shared.icon(forFile: url.path) }
        }
    }
}

private struct FinderItemIcon: View {
    let icon: NSImage?
    let fallback: String
    let side: CGFloat

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Image(systemName: fallback)
                    .font(.system(size: side * 0.72, weight: .medium))
                    .foregroundStyle(AdaptiveColors.notchSurfaceSecondaryText)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

// MARK: - Live activity

extension ToolbeltDroplet: LiveActivityProviding {
    public var liveActivityState: AnyPublisher<LiveActivityState?, Never> {
        liveActivityPublisher
    }

    public func makeCompactLeading() -> AnyView {
        AnyView(CompactLeading(droplet: self, side: 16))
    }

    public func makeCompactTrailing() -> AnyView {
        AnyView(CompactTrailing(droplet: self))
    }

    public func makeCompactLeading(context: CompactLiveActivityContext) -> AnyView {
        AnyView(CompactLeading(droplet: self, side: min(context.slotSize.height, 18)))
    }

    public func makeCompactTrailing(context: CompactLiveActivityContext) -> AnyView {
        AnyView(CompactTrailing(droplet: self))
    }

    public func makeCompanionCompact(context: CompactLiveActivityContext) -> AnyView {
        // The round pill beside one of Droppy's own activities: the same
        // mark as the left wing, sized for the pill's square.
        let side = min(context.slotSize.width, context.slotSize.height)
        return AnyView(CompactLeading(droplet: self, side: max(10, side * 0.72)))
    }

    public func makeExpanded(context: LiveActivityContext) -> AnyView { AnyView(EmptyView()) }

    public func makeCompanionDetail(context: LiveActivityContext) -> AnyView? { nil }
}

/// The left wing: the stack of cut files.
private struct CompactLeading: View {
    @ObservedObject var droplet: ToolbeltDroplet
    let side: CGFloat

    var body: some View {
        FileStackView(icons: droplet.cutIcons, count: 0, side: side)
    }
}

/// The right wing: how many files are cut.
private struct CompactTrailing: View {
    @ObservedObject var droplet: ToolbeltDroplet

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "scissors")
                .font(.system(size: DroppyLiveActivityMetrics.labelFontSize - 2, weight: .semibold))
            Text(verbatim: "\(droplet.cutFiles.count)")
                .font(.system(size: DroppyLiveActivityMetrics.labelFontSize, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(AdaptiveColors.notchSurfacePrimaryText)
    }
}

// MARK: - Settings

extension ToolbeltDroplet: SettingsPaneProviding {
    public func makeSettingsPane(context: SettingsPaneContext) -> AnyView {
        AnyView(ToolbeltSettings(droplet: self))
    }

    public var settingsSearchEntries: [SettingsSearchEntry] {
        [
            SettingsSearchEntry(title: "Cut and paste in Finder", keywords: ["cut", "paste", "move"]),
        ]
    }
}

private struct ToolbeltSettings: View {
    @ObservedObject var droplet: ToolbeltDroplet

    var body: some View {
        DropletSettingsPane {
            DropletSettingsSection {
                settingsSectionHeader("Cut and paste")
            } content: {
                DropletSettingsCard {
                    DropletToggleRow(
                        title: "Cut and paste files in Finder",
                        subtitle: "⌘X cuts the selection, ⌘V moves it to the current folder, and Esc cancels the cut.",
                        isOn: droplet.binding("cutPasteEnabled", default: true)
                    )
                    DropletToggleRow(
                        title: "Open the notch when files are cut",
                        subtitle: "The notch opens on the stack and stays open until you paste, drag the files out or close it.",
                        isOn: droplet.binding("opensShelfOnCut", default: true)
                    )
                    DropletToggleRow(
                        title: "Flying files",
                        subtitle: "Files fly into the notch when you cut them and back out when you paste.",
                        isOn: droplet.binding("flightEnabled", default: true)
                    )
                }
            }

            DropletSettingsSection {
                settingsSectionHeader("Permission")
            } content: {
                DropletSettingsCard {
                    DropletControlRow(
                        title: droplet.isAccessibilityTrusted ? "Accessibility is on" : "Accessibility is off",
                        infoTip: "File Shuttle uses Droppy's Accessibility access to handle ⌘X and ⌘V in Finder."
                    ) {
                        if droplet.isAccessibilityTrusted {
                            DropletValuePill(text: "Granted")
                        } else {
                            Button("Allow…") { droplet.requestAccessibility() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    if let problem = droplet.tapProblem {
                        DropletControlRow(title: problem) {
                            Button("Open Settings") { droplet.openAccessibilitySettings() }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }
}
