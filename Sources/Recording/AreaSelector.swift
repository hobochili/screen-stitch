import AppKit
import SwiftUI

// Dims every screen and lets the user drag out a rectangle, which is used as soon as they let go. Reports the screen
// and the rectangle in that screen's coordinates (points, bottom-left origin), or nil if they press Esc. Moving and
// resizing it afterwards is AreaEditor's job. For a screenshot, the screens stay undimmed until a drag starts, and a bar
// on each screen also offers a window, that whole screen or the last area. The app stays in the background so its main
// window doesn't come forward.
@MainActor
final class AreaSelector {
    enum Pick: Equatable {
        case area(NSScreen, CGRect)
        case window(CGWindowID)
        case screen(NSScreen)
        case lastArea
    }

    // A window that can be clicked, in screen coordinates (points, from the bottom left of the main display).
    struct WindowSpot: Equatable {
        let id: CGWindowID
        let frame: CGRect
    }

    // What a screenshot offers besides dragging. Windows are front to back. The last area is in screen coordinates.
    struct Choices {
        var windows: [WindowSpot]
        var lastArea: CGRect?
    }

    // The frontmost window under the point.
    static func window(at point: CGPoint, in windows: [WindowSpot]) -> WindowSpot? {
        windows.first { $0.frame.contains(point) }
    }

    private final class OverlayWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    // A screenshot's overlay is a panel that never activates the app, so it shows over another app's full-screen window
    // and the main window stays where it is.
    private final class OverlayPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private final class SelectionView: NSView {
        var onBegin: (() -> Void)?
        var onConfirm: ((CGRect) -> Void)?
        var onMove: ((CGPoint) -> Void)?
        var onClick: (() -> Void)?
        var hint: String? = "Drag to select the area to record. Press Esc to cancel." {
            didSet { needsDisplay = true }
        }
        var dimsBeforeDrag = true
        // While true, a click picks the window under the pointer instead of starting an area.
        var picksWindows = false {
            didSet { clear() }
        }
        var highlight: CGRect? {
            didSet { if highlight != oldValue { needsDisplay = true } }
        }
        var outline: CGRect? {
            didSet { if outline != oldValue { needsDisplay = true } }
        }
        private var selection: CGRect?
        private var origin: CGPoint?

        override var acceptsFirstResponder: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        func tracksPointer() {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }

        func clear() {
            selection = nil
            origin = nil
            needsDisplay = true
        }

        override func mouseMoved(with event: NSEvent) {
            onMove?(window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation)
            let point = convert(event.locationInWindow, from: nil)
            if subviews.contains(where: { $0.frame.contains(point) }) {
                NSCursor.arrow.set()
            } else {
                (picksWindows ? NSCursor.pointingHand : .crosshair).set()
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard !picksWindows else { return }
            onBegin?()
            window?.makeKey()
            origin = convert(event.locationInWindow, from: nil)
            selection = nil
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            let point = convert(event.locationInWindow, from: nil)
            let rect = CGRect(
                x: min(origin.x, point.x), y: min(origin.y, point.y),
                width: abs(point.x - origin.x), height: abs(point.y - origin.y)
            )
            selection = rect.intersection(bounds).integral
            needsDisplay = true
            NSCursor.crosshair.set()
        }

        override func mouseUp(with event: NSEvent) {
            if picksWindows {
                onClick?()
                return
            }
            origin = nil
            if let selection, selection.width >= AreaGeometry.minimumSize, selection.height >= AreaGeometry.minimumSize {
                onConfirm?(selection)
            } else {
                clear()
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            // Never fully clear, so a click lands here rather than on the window underneath.
            NSColor.black.withAlphaComponent(dimsBeforeDrag || picksWindows || selection != nil ? 0.35 : 0.01).setFill()
            bounds.fill()
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 15, weight: .medium),
                .foregroundColor: NSColor.white,
            ]
            if let highlight {
                NSColor.clear.setFill()
                highlight.fill(using: .copy)
                let path = NSBezierPath(rect: highlight.insetBy(dx: 1.5, dy: 1.5))
                path.lineWidth = 3
                NSColor.controlAccentColor.setStroke()
                path.stroke()
            }
            if let outline {
                let path = NSBezierPath(rect: outline.insetBy(dx: -1.5, dy: -1.5))
                path.lineWidth = 3
                NSColor.black.withAlphaComponent(0.45).setStroke()
                path.stroke()
                path.lineWidth = 1.5
                path.setLineDash([6, 4], count: 2, phase: 0)
                NSColor.white.setStroke()
                path.stroke()
            }
            guard let selection else {
                if let hint {
                    let text = hint as NSString
                    let size = text.size(withAttributes: attributes)
                    text.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
                }
                return
            }
            NSColor.clear.setFill()
            selection.fill(using: .copy)
            NSColor.white.setStroke()
            NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5)).stroke()
            let label = "\(Int(selection.width))×\(Int(selection.height))" as NSString
            let size = label.size(withAttributes: attributes)
            let above = selection.maxY + 8
            label.draw(at: CGPoint(x: selection.minX, y: above + size.height < bounds.maxY ? above : selection.maxY - size.height - 8), withAttributes: attributes)
        }
    }

    // The screenshot's choices, along the bottom of each screen.
    private struct ChoicesBar: View {
        let picksWindows: Bool
        let hasLastArea: Bool
        let pickWindows: () -> Void
        let pickScreen: () -> Void
        let pickLastArea: () -> Void
        let showLastArea: (Bool) -> Void
        let cancel: () -> Void

        var body: some View {
            VStack(spacing: 8) {
                if picksWindows {
                    Text("Click a window to take it")
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(Color.black.opacity(0.75), in: Capsule())
                }
                bar
            }
            .foregroundStyle(.white)
            .fixedSize()
        }

        private var bar: some View {
            HStack(spacing: 2) {
                choice("Window", systemImage: "macwindow", selected: picksWindows, action: pickWindows)
                    .help(picksWindows ? "Drag out an area instead" : "Click a window to take it")
                choice("Entire Screen", systemImage: "display", action: pickScreen)
                    .help("Take this whole screen")
                choice("Last Area", systemImage: "rectangle.dashed", action: pickLastArea)
                    .disabled(!hasLastArea)
                    .opacity(hasLastArea ? 1 : 0.45)
                    .onHover(perform: showLastArea)
                    .help(hasLastArea ? "Take the area you took last time" : "Once you've taken an area, it's offered here")
                Rectangle()
                    .fill(.white.opacity(0.25))
                    .frame(width: 1, height: 22)
                    .padding(.horizontal, 4)
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Cancel (Esc)")
            }
            .padding(5)
            .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 11))
        }

        private func choice(_ title: LocalizedStringKey, systemImage: String, selected: Bool = false,
                            action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Label(title, systemImage: systemImage)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(selected ? Color.white.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var overlays: [(screen: NSScreen, window: NSWindow, view: SelectionView, bar: FirstClickHostingView<ChoicesBar>?)] = []
    private var keyMonitor: Any?
    private let choices: Choices?
    private let completion: (Pick?) -> Void
    private var picksWindows = false
    private var hovered: WindowSpot?

    convenience init(completion: @escaping ((screen: NSScreen, rect: CGRect)?) -> Void) {
        self.init(choices: nil) { pick in
            if case let .area(screen, rect)? = pick {
                completion((screen, rect))
            } else {
                completion(nil)
            }
        }
    }

    init(choices: Choices?, completion: @escaping (Pick?) -> Void) {
        self.choices = choices
        self.completion = completion
        if choices == nil {
            NSApp.activate()
        } else {
            setsCursorInBackground()
        }
        NSCursor.crosshair.set()
        // Esc cancels whichever overlay is key, or none if activation hasn't landed yet.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.finish(nil) }
            return nil
        }
        let mouse = NSEvent.mouseLocation
        let keyScreen = NSScreen.screens.first { $0.frame.contains(mouse) }
        for screen in NSScreen.screens {
            let window = choices == nil
                ? OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
                : OverlayPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .screenSaver
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onBegin = { [weak self, weak view] in self?.clearSelections(except: view) }
            view.onConfirm = { [weak self] rect in self?.finish(.area(screen, rect)) }
            window.contentView = view
            window.setFrame(screen.frame, display: false)
            var host: FirstClickHostingView<ChoicesBar>?
            if choices != nil {
                window.canHide = false
                view.hint = nil
                view.dimsBeforeDrag = false
                view.tracksPointer()
                view.onMove = { [weak self] point in self?.hover(at: point) }
                view.onClick = { [weak self] in self?.pickHoveredWindow() }
                host = FirstClickHostingView(rootView: bar(for: screen))
                view.addSubview(host!)
            }
            if screen == keyScreen {
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(view)
            } else {
                window.orderFrontRegardless()
            }
            overlays.append((screen, window, view, host))
        }
        placeBars()
    }

    private func bar(for screen: NSScreen) -> ChoicesBar {
        ChoicesBar(picksWindows: picksWindows, hasLastArea: choices?.lastArea != nil, pickWindows: { [weak self] in
            self?.togglePickingWindows()
        }, pickScreen: { [weak self] in
            self?.finish(.screen(screen))
        }, pickLastArea: { [weak self] in
            self?.finish(.lastArea)
        }, showLastArea: { [weak self] shown in
            self?.showLastArea(shown)
        }, cancel: { [weak self] in
            self?.finish(nil)
        })
    }

    // Centered near the bottom of each screen, above the Dock.
    private func placeBars() {
        for overlay in overlays {
            guard let bar = overlay.bar else { continue }
            let size = bar.fittingSize
            let bottom = overlay.screen.visibleFrame.minY - overlay.screen.frame.minY + 28
            bar.frame = CGRect(x: ((overlay.view.bounds.width - size.width) / 2).rounded(), y: bottom, width: size.width, height: size.height)
        }
    }

    private func togglePickingWindows() {
        picksWindows.toggle()
        hovered = nil
        for overlay in overlays {
            overlay.view.picksWindows = picksWindows
            overlay.view.highlight = nil
            overlay.bar?.rootView = bar(for: overlay.screen)
        }
        placeBars()
        if picksWindows {
            hover(at: NSEvent.mouseLocation)
        }
    }

    private func hover(at point: CGPoint) {
        guard picksWindows, let choices else { return }
        let spot = Self.window(at: point, in: choices.windows)
        guard spot != hovered else { return }
        hovered = spot
        for overlay in overlays {
            overlay.view.highlight = spot.map { $0.frame.offsetBy(dx: -overlay.screen.frame.minX, dy: -overlay.screen.frame.minY) }
        }
    }

    private func pickHoveredWindow() {
        hover(at: NSEvent.mouseLocation)
        if let hovered {
            finish(.window(hovered.id))
        }
    }

    private func showLastArea(_ shown: Bool) {
        for overlay in overlays {
            overlay.view.outline = shown ? choices?.lastArea?.offsetBy(dx: -overlay.screen.frame.minX, dy: -overlay.screen.frame.minY) : nil
        }
    }

    private func clearSelections(except keep: SelectionView?) {
        for overlay in overlays where overlay.view !== keep {
            overlay.view.clear()
        }
    }

    func cancel() {
        finish(nil)
    }

    private func finish(_ result: Pick?) {
        guard !overlays.isEmpty else { return }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        overlays.forEach { $0.window.orderOut(nil) }
        overlays = []
        NSCursor.arrow.set()
        completion(result)
    }
}
