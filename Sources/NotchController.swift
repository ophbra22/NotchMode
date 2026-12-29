import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class NotchUIState: ObservableObject {
    @Published var expanded = false
    @Published var hovered: String?
    @Published var dropTargeted = false
    var itemFrames: [String: CGRect] = [:]
    var draggingOut = false
}

struct NotchGeometry {
    var notchWidth: CGFloat
    var barHeight: CGFloat
    var wing: CGFloat = 150
    var shelfHeight: CGFloat = 84
    var panelSize: CGSize

    var shapeWidth: CGFloat { notchWidth + wing * 2 }
    var shapeX: CGFloat { (panelSize.width - shapeWidth) / 2 }

    func shapeRect(expanded: Bool) -> CGRect {
        CGRect(x: shapeX, y: 0, width: shapeWidth, height: barHeight + (expanded ? shelfHeight : 0))
    }

    @MainActor
    static func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        // Several displays: use the primary display (the one that holds the menu bar, screens[0]).
        if screens.count > 1 { return screens.first }
        // MacBook alone: its own (notched) screen, exactly as before.
        return screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? screens.first
    }

    @MainActor
    static func make(for s: NSScreen?) -> NotchGeometry {
        var nw: CGFloat = 190
        var bh: CGFloat = 32
        if let s {
            bh = s.frame.maxY - s.visibleFrame.maxY
            if s.safeAreaInsets.top > 0 {
                bh = s.safeAreaInsets.top
                if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
                    let gap = r.minX - l.maxX
                    if gap >= 120 && gap <= 260 { nw = gap }
                }
            }
        }
        if bh < 24 { bh = 32 }
        let g = NotchGeometry(notchWidth: nw, barHeight: bh, panelSize: .zero)
        let w = max(g.shapeWidth + 300, 820)
        return NotchGeometry(notchWidth: nw, barHeight: bh, panelSize: CGSize(width: w, height: bh + g.shelfHeight + 230))
    }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class NotchHostingView: NSHostingView<NotchRootView> {
    weak var controller: NotchController?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func rightMouseDown(with event: NSEvent) {
        if let m = controller?.makeMenu() {
            NSMenu.popUpContextMenu(m, with: event, for: self)
        }
    }
}

@MainActor
final class NotchController: NSObject {
    let store: UsageStore
    let awake: KeepAwake
    let shelf: ShelfStore
    let ui: NotchUIState

    private var panel: NotchPanel!
    private var geo = NotchGeometry(notchWidth: 190, barHeight: 32, panelSize: CGSize(width: 820, height: 400))
    private var timer: Timer?
    private var insideSince: Date?
    private var outsideSince: Date?
    private var wasPressed = false
    private var dragCountAtPress = 0
    private var dropView: DropTargetView?

    init(store: UsageStore, awake: KeepAwake, shelf: ShelfStore, ui: NotchUIState) {
        self.store = store
        self.awake = awake
        self.shelf = shelf
        self.ui = ui
        super.init()
    }

    func show() {
        let p = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel = p
        layout()
        p.orderFrontRegardless()

        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screensChanged() {
        layout()
    }

    private func layout() {
        let screen = NotchGeometry.targetScreen()
        geo = NotchGeometry.make(for: screen)
        let f = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = CGPoint(x: f.midX - geo.panelSize.width / 2, y: f.maxY - geo.panelSize.height)
        panel.setFrame(CGRect(origin: origin, size: geo.panelSize), display: true)
        ui.itemFrames = [:]
        let host = NotchHostingView(rootView: NotchRootView(store: store, awake: awake, shelf: shelf, ui: ui, geo: geo))
        host.controller = self
        host.sizingOptions = []
        let bounds = CGRect(origin: .zero, size: geo.panelSize)
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        let container = NSView(frame: bounds)
        container.addSubview(host)
        let drop = DropTargetView(frame: bounds)
        drop.autoresizingMask = [.width, .height]
        drop.controller = self
        drop.isHidden = true
        container.addSubview(drop)
        dropView = drop
        panel.contentView = container
    }

    // Mouse tracking: decides click-through, hover cards and expansion.
    private func poll() {
        let pressed = (NSEvent.pressedMouseButtons & 1) != 0
        let dragPB = NSPasteboard(name: .drag)
        if pressed && !wasPressed { dragCountAtPress = dragPB.changeCount }
        wasPressed = pressed
        if !pressed && ui.draggingOut { ui.draggingOut = false }
        let externalDrag = pressed && !ui.draggingOut && dragPB.changeCount != dragCountAtPress

        let m = NSEvent.mouseLocation
        let pf = panel.frame
        let p = CGPoint(x: m.x - pf.minX, y: pf.maxY - m.y)
        let collapsedR = geo.shapeRect(expanded: false)
        let currentR = geo.shapeRect(expanded: ui.expanded)
        let inside = currentR.insetBy(dx: -1, dy: -3).contains(p)
        let dragNear = externalDrag && (collapsedR.insetBy(dx: -40, dy: -30).contains(p)
                                        || (ui.expanded && currentR.insetBy(dx: -12, dy: -12).contains(p)))

        var hov: String? = nil
        if inside && !pressed {
            for (id, f) in ui.itemFrames where f.insetBy(dx: -5, dy: -6).contains(p) { hov = id }
        }
        if ui.hovered != hov {
            ui.hovered = hov
            if let h = hov, ProviderID(rawValue: h) != nil { store.refreshIfStale(45) }
        }

        let now = Date()
        if inside {
            outsideSince = nil
            if insideSince == nil { insideSince = now }
        } else {
            insideSince = nil
            if outsideSince == nil { outsideSince = now }
        }

        if !ui.expanded {
            if dragNear || (inside && hov == nil && now.timeIntervalSince(insideSince ?? now) > 0.2) {
                ui.expanded = true
                shelf.prune()
            }
        } else if !inside && !dragNear && !ui.draggingOut && now.timeIntervalSince(outsideSince ?? now) > 0.35 {
            ui.expanded = false
        }

        // The drop catcher only exists during an external drag, so normal clicks reach the UI.
        if let dv = dropView, dv.isHidden == dragNear { dv.isHidden = !dragNear }
        if !dragNear && ui.dropTargeted { ui.dropTargeted = false }

        let wantIgnore = !(inside || dragNear)
        if panel.ignoresMouseEvents != wantIgnore { panel.ignoresMouseEvents = wantIgnore }
    }

    // MARK: drops

    func dropRect() -> CGRect {
        geo.shapeRect(expanded: ui.expanded).insetBy(dx: -14, dy: -14)
    }

    func acceptDrop(_ pb: NSPasteboard) -> Bool {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            shelf.add(urls)
            return true
        }
        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver], !promises.isEmpty {
            for r in promises { shelf.receive(r) }
            return true
        }
        if let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            shelf.addData(png, name: "Image \(f.string(from: Date())).png")
            return true
        }
        return false
    }

    // MARK: right-click menu

    func makeMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item("רענן עכשיו", #selector(refreshNow)))
        let login = item("פתח בהפעלת המחשב", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(login)
        m.addItem(item("נקה את המדף", #selector(clearShelf)))
        m.addItem(.separator())
        m.addItem(item("יציאה מ-NotchMode", #selector(quit)))
        return m
    }

    private func item(_ title: String, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        return i
    }

    @objc private func refreshNow() { store.refresh() }
    @objc private func clearShelf() { shelf.clear() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("NotchMode login item: \(error)")
        }
    }
}

/// Catches drops of files, file promises (screenshot thumbnails, Photos, browsers) and raw images.
/// It is shown only while something is being dragged near the notch.
final class DropTargetView: NSView {
    weak var controller: NotchController?

    override init(frame: NSRect) {
        super.init(frame: frame)
        var types: [NSPasteboard.PasteboardType] = [.fileURL, .tiff, .png]
        types += NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        registerForDraggedTypes(types)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    private func op(_ s: NSDraggingInfo) -> NSDragOperation {
        guard let c = controller else { return [] }
        let p = convert(s.draggingLocation, from: nil)
        let inside = c.dropRect().contains(p)
        if c.ui.dropTargeted != inside { c.ui.dropTargeted = inside }
        return inside ? .copy : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { op(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { op(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { controller?.ui.dropTargeted = false }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let c = controller else { return false }
        let ok = c.dropRect().contains(convert(sender.draggingLocation, from: nil)) && c.acceptDrop(sender.draggingPasteboard)
        c.ui.dropTargeted = false
        return ok
    }
}
