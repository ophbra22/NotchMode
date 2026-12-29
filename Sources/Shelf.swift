import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Where shelf copies live. Copies are APFS clones, so they are instant and take no extra space.
let shelfStoreDir: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("NotchMode/Shelf", isDirectory: true)

/// The file shelf: dropping a file keeps a COPY of it (the original stays where it was),
/// and dragging out always drops another copy.
@MainActor
final class ShelfStore: ObservableObject {
    @Published var items: [URL] = []

    init() {
        let paths = UserDefaults.standard.stringArray(forKey: "shelf") ?? []
        items = paths.map { URL(fileURLWithPath: $0) }
        prune()
    }

    func add(_ urls: [URL]) {
        for src in urls {
            if src.path.hasPrefix(shelfStoreDir.path) { continue }
            Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                let dir = shelfStoreDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
                do {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    let dst = dir.appendingPathComponent(src.lastPathComponent)
                    try fm.copyItem(at: src, to: dst)
                    await MainActor.run { self.insert(dst) }
                } catch {
                    try? fm.removeItem(at: dir)
                    NSLog("NotchMode shelf copy failed: \(error)")
                }
            }
        }
    }

    private let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Files that only exist as a promise (screenshot thumbnail, Photos, Mail…) are written straight into the shelf.
    func receive(_ r: NSFilePromiseReceiver) {
        let dir = shelfStoreDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        r.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: promiseQueue) { url, error in
            if let error {
                NSLog("NotchMode promise failed: \(error)")
                return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.insert(url) }
            }
        }
    }

    func addData(_ data: Data, name: String) {
        let dir = shelfStoreDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dst = dir.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: dst)
            insert(dst)
        } catch {
            NSLog("NotchMode image save failed: \(error)")
        }
    }

    private func insert(_ u: URL) {
        if items.contains(u) { return }
        items.append(u)
        save()
    }

    func remove(_ u: URL) {
        deleteStored(u)
        items.removeAll { $0 == u }
        save()
    }

    func clear() {
        for u in items { deleteStored(u) }
        items.removeAll()
        save()
    }

    func prune() {
        let kept = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if kept != items { items = kept }
        save()
    }

    private func deleteStored(_ u: URL) {
        guard u.path.hasPrefix(shelfStoreDir.path) else { return }
        try? FileManager.default.removeItem(at: u.deletingLastPathComponent())
    }

    private func save() {
        UserDefaults.standard.set(items.map { $0.path }, forKey: "shelf")
    }
}

enum ShelfDrop {
    @MainActor
    static func handle(_ providers: [NSItemProvider], shelf: ShelfStore) -> Bool {
        let type = UTType.fileURL.identifier
        var accepted = false
        for p in providers where p.hasItemConformingToTypeIdentifier(type) {
            accepted = true
            p.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                var url: URL?
                if let d = item as? Data { url = URL(dataRepresentation: d, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                else if let s = item as? String { url = URL(string: s) }
                guard let u = url else { return }
                let path = (u as NSURL).filePathURL ?? u
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { shelf.add([path.standardizedFileURL]) }
                }
            }
        }
        return accepted
    }
}

@MainActor
enum FileIcons {
    static var cache: [String: NSImage] = [:]

    static func icon(_ url: URL) -> NSImage {
        if let c = cache[url.path] { return c }
        var img: NSImage? = nil
        if let t = UTType(filenameExtension: url.pathExtension), t.conforms(to: .image),
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int, size < 40_000_000 {
            img = NSImage(contentsOf: url)
        }
        let result = img ?? NSWorkspace.shared.icon(forFile: url.path)
        cache[url.path] = result
        return result
    }
}

// MARK: - Drag out (AppKit, supports dragging several files at once)

final class DragSourceView: NSView, NSDraggingSource {
    var urls: () -> [URL] = { [] }
    var onStart: () -> Void = {}
    var onEnd: (NSDragOperation) -> Void = { _ in }
    var onDoubleClick: (() -> Void)?
    private var downEvent: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        downEvent = event
        if event.clickCount >= 2, let dc = onDoubleClick {
            downEvent = nil
            dc()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = downEvent else { return }
        let dx = event.locationInWindow.x - d.locationInWindow.x
        let dy = event.locationInWindow.y - d.locationInWindow.y
        guard hypot(dx, dy) > 3 else { return }
        downEvent = nil
        let list = urls()
        guard !list.isEmpty else { return }
        let p = convert(event.locationInWindow, from: nil)
        var items: [NSDraggingItem] = []
        for (i, u) in list.enumerated() {
            let it = NSDraggingItem(pasteboardWriter: u as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: u.path)
            icon.size = NSSize(width: 48, height: 48)
            let off = CGFloat(min(i, 6) * 5)
            it.setDraggingFrame(NSRect(x: p.x - 24 + off, y: p.y - 24 - off, width: 48, height: 48), contents: icon)
            items.append(it)
        }
        onStart()
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }

    override func mouseUp(with event: NSEvent) {
        downEvent = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onEnd(operation)
    }
}

struct DragSource: NSViewRepresentable {
    var urls: () -> [URL]
    var onStart: () -> Void
    var onEnd: (NSDragOperation) -> Void
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> DragSourceView {
        let v = DragSourceView()
        apply(v)
        return v
    }

    func updateNSView(_ v: DragSourceView, context: Context) {
        apply(v)
    }

    private func apply(_ v: DragSourceView) {
        v.urls = urls
        v.onStart = onStart
        v.onEnd = onEnd
        v.onDoubleClick = onDoubleClick
    }
}
