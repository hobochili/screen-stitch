import AppKit
import ScreenCaptureKit
import SwiftUI

// What a screenshot takes. An area is in points from the top left of its display.
enum ScreenshotTarget: Equatable {
    case area(display: CGDirectDisplayID, rect: CGRect)
    case display(CGDirectDisplayID)
    case window(CGWindowID)
}

// What was picked on the overlay. An area comes with its display's frame, and is in points from that display's bottom
// left, as AreaSelector gives it.
enum ScreenshotPick: Equatable {
    case area(display: CGDirectDisplayID, screen: CGRect, rect: CGRect)
    case display(CGDirectDisplayID)
    case window(CGWindowID)
    case lastArea
}

// ScreenCaptureKit, as screenshots use it.
@MainActor
protocol ScreenshotSource: AnyObject {
    // Screen Recording permission, the same as recording needs.
    var canCapture: Bool { get }
    func askForPermission()
    // The picture, and its pixels per point.
    func capture(_ target: ScreenshotTarget) async throws -> (image: CGImage, scale: CGFloat)
}

// What screenshots put on screen.
@MainActor
protocol ScreenshotScreens: AnyObject {
    // The windows a click can take, front to back.
    func windows() -> [AreaSelector.WindowSpot]
    func select(_ choices: AreaSelector.Choices, done: @escaping (ScreenshotPick?) -> Void)
    func cancelSelection()
    func open(_ shot: Screenshot)
    func explainPermission()
    func report(_ message: String)
}

// The screenshot shortcut: the overlay, then the picture, then an editor to cover parts of it and copy or save it.
// An image file opens in the same editor. Text on the Redact Text list is covered as the editor opens.
@MainActor
final class ScreenshotFlow {
    private weak var model: StitchModel?
    private let source: ScreenshotSource
    private let screens: ScreenshotScreens
    private let escapeKey = GlobalHotKeys(signature: 0x5353_5343)
    // The last area taken, by its display, in points from that display's top left, and in screen coordinates for the
    // overlay to show.
    private(set) var lastArea: (display: CGDirectDisplayID, rect: CGRect, onScreen: CGRect)?
    private(set) var isSelecting = false

    init(model: StitchModel, source: ScreenshotSource, screens: ScreenshotScreens) {
        self.model = model
        self.source = source
        self.screens = screens
    }

    func start() {
        guard let model, !isSelecting, model.recording.state != .selectingArea else { return }
        guard source.canCapture else {
            source.askForPermission()
            screens.explainPermission()
            return
        }
        isSelecting = true
        // The overlay leaves the app in the background, where Esc may not reach it otherwise.
        if model.useGlobalShortcuts {
            _ = escapeKey.register([.init(keyCode: 53, modifiers: 0, label: "Esc") { [weak self] in self?.screens.cancelSelection() }])
        }
        screens.select(AreaSelector.Choices(windows: screens.windows(), lastArea: lastArea?.onScreen)) { [weak self] pick in
            self?.picked(pick)
        }
    }

    private func picked(_ pick: ScreenshotPick?) {
        isSelecting = false
        escapeKey.unregister()
        guard let pick, let target = target(for: pick) else { return }
        Task { await take(target) }
    }

    private func target(for pick: ScreenshotPick) -> ScreenshotTarget? {
        switch pick {
        case let .area(display, screen, rect):
            let area = CGRect(x: rect.minX, y: screen.height - rect.maxY, width: rect.width, height: rect.height)
            lastArea = (display, area, rect.offsetBy(dx: screen.minX, dy: screen.minY))
            return .area(display: display, rect: area)
        case .lastArea:
            return lastArea.map { .area(display: $0.display, rect: $0.rect) }
        case let .display(id):
            return .display(id)
        case let .window(id):
            return .window(id)
        }
    }

    private func take(_ target: ScreenshotTarget) async {
        do {
            let (image, scale) = try await source.capture(target)
            edit(Screenshot(image: image, scale: scale))
        } catch {
            screens.report("Couldn't take the screenshot: \(error.localizedDescription)")
        }
    }

    func open(_ url: URL) {
        guard let (image, scale) = Screenshot.load(url) else {
            screens.report("Couldn't open “\(url.lastPathComponent)”. It isn't an image Screen Stitch can read.")
            return
        }
        edit(Screenshot(image: image, scale: scale, original: url))
    }

    private func edit(_ shot: Screenshot) {
        shot.cover(model?.activeHiddenText ?? [], fromList: true)
        shot.readWords()
        screens.open(shot)
    }
}

enum ScreenshotError: LocalizedError {
    case gone(String)

    var errorDescription: String? {
        switch self {
        case let .gone(message): message
        }
    }
}

// The real ScreenCaptureKit behind screenshots. Like recordings, a display or area leaves out Screen Stitch's own
// windows, the overlay included.
@MainActor
final class LiveScreenshotSource: ScreenshotSource {
    var canCapture: Bool { CGPreflightScreenCaptureAccess() }

    func askForPermission() {
        CGRequestScreenCaptureAccess()
    }

    func capture(_ target: ScreenshotTarget) async throws -> (image: CGImage, scale: CGFloat) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let ours = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        let filter: SCContentFilter
        var area: CGRect?
        switch target {
        case let .window(id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else {
                throw ScreenshotError.gone("The window closed before it could be taken.")
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
        case let .display(id), let .area(id, _):
            guard let display = content.displays.first(where: { $0.displayID == id }) else {
                throw ScreenshotError.gone("The display isn't connected anymore.")
            }
            filter = SCContentFilter(display: display, excludingApplications: ours, exceptingWindows: [])
            if case let .area(_, rect) = target {
                area = rect
            }
        }
        let scale = CGFloat(filter.pointPixelScale)
        let points = area?.size ?? filter.contentRect.size
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((points.width * scale).rounded()))
        configuration.height = max(1, Int((points.height * scale).rounded()))
        configuration.showsCursor = false
        if let area {
            configuration.sourceRect = area
        }
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        return (image, scale)
    }
}

// The real overlay and editor windows.
@MainActor
final class LiveScreenshotScreens: ScreenshotScreens {
    private weak var model: StitchModel?
    private var selector: AreaSelector?
    private var editors: [NSWindow] = []

    init(model: StitchModel) {
        self.model = model
    }

    // Other apps' ordinary windows big enough to click. Screen Stitch's own are left out, as they are from recordings.
    func windows() -> [AreaSelector.WindowSpot] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        let ours = ProcessInfo.processInfo.processIdentifier
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return list.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0, info[kCGWindowOwnerPID as String] as? pid_t != ours,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary),
                  bounds.width >= AreaGeometry.minimumSize, bounds.height >= AreaGeometry.minimumSize else { return nil }
            return .init(id: id, frame: CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height))
        }
    }

    func select(_ choices: AreaSelector.Choices, done: @escaping (ScreenshotPick?) -> Void) {
        selector = AreaSelector(choices: choices) { [weak self] pick in
            self?.selector = nil
            done(pick.flatMap(Self.screenshotPick))
        }
    }

    private static func screenshotPick(_ pick: AreaSelector.Pick) -> ScreenshotPick? {
        switch pick {
        case let .area(screen, rect): screen.displayID.map { .area(display: $0, screen: screen.frame, rect: rect) }
        case let .screen(screen): screen.displayID.map { .display($0) }
        case let .window(id): .window(id)
        case .lastArea: .lastArea
        }
    }

    func cancelSelection() {
        selector?.cancel()
    }

    // Sized to show the picture at its own size where it fits, on the screen with the pointer.
    func open(_ shot: Screenshot) {
        guard let model else { return }
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
                              defer: false)
        window.isReleasedWhenClosed = false
        window.title = shot.original?.lastPathComponent ?? "Screenshot"
        window.subtitle = "\(shot.image.width)×\(shot.image.height)"
        let controller = NSHostingController(rootView: ScreenshotEditor(shot: shot) { [weak window] in window?.close() }
            .environment(model))
        controller.sizingOptions = []
        window.contentViewController = controller
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let points = CGSize(width: CGFloat(shot.image.width) / shot.scale, height: CGFloat(shot.image.height) / shot.scale)
        let chrome = CGSize(width: 2 * ScreenshotEditor.margin, height: 2 * ScreenshotEditor.margin + ScreenshotEditor.controlsHeight)
        window.contentMinSize = CGSize(width: 620, height: 360)
        window.setContentSize(CGSize(width: min(max(points.width + chrome.width, 620), visible.width * 0.9),
                                     height: min(max(points.height + chrome.height, 360), visible.height * 0.9 - 28)))
        window.setFrameOrigin(CGPoint(x: visible.midX - window.frame.width / 2, y: visible.midY - window.frame.height / 2))
        editors.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.editors.removeAll { $0 === window } }
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func explainPermission() {
        let alert = NSAlert()
        alert.messageText = "Screen Stitch needs Screen Recording access to take screenshots"
        alert.informativeText = "Turn on Screen Stitch in System Settings › Privacy & Security › Screen & System Audio Recording, then quit and reopen Screen Stitch."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            model?.openScreenRecordingSettings()
        }
    }

    func report(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        NSApp.activate()
        alert.runModal()
    }
}
