import AppKit
import LuminaBootable
import SwiftUI

struct QEMUDisplayView: NSViewRepresentable {
    let sockets: QEMUWindows.DisplaySockets

    func makeNSView(context: Context) -> RFBView {
        let view = RFBView()
        view.connect(screens: [sockets.boot.path, sockets.gpu.path])
        return view
    }

    func updateNSView(_ nsView: RFBView, context: Context) {}

    static func dismantleNSView(_ nsView: RFBView, coordinator: ()) {
        nsView.disconnect()
    }
}

enum ScreenContent {
    static func isBlank(_ frame: RFBClient.Frame) -> Bool {
        let stepX = max(1, frame.width / 128), stepY = max(1, frame.height / 256)
        var top = Int.max, bottom = Int.min
        for y in stride(from: 0, to: frame.height, by: stepY) {
            for x in stride(from: 0, to: frame.width, by: stepX) {
                let i = (y * frame.width + x) * 4
                if frame.pixels[i] > 16 || frame.pixels[i + 1] > 16 || frame.pixels[i + 2] > 16 {
                    top = min(top, y)
                    bottom = max(bottom, y)
                    break
                }
            }
        }
        return top == .max || bottom - top <= 32
    }
}

final class RFBView: NSView {
    private struct Screen {
        var client: RFBClient?
        var image: CGImage?
        var size = CGSize(width: 800, height: 600)
        var live = false
    }

    private var screens: [Screen] = []
    private var active = 0
    private var buttons: UInt8 = 0
    private var modifiers: NSEvent.ModifierFlags = []
    private var tracking: NSTrackingArea?
    private var client: RFBClient? { screens.indices.contains(active) ? screens[active].client : nil }
    private var frameSize: CGSize { screens.indices.contains(active) ? screens[active].size : CGSize(width: 800, height: 600) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspect
        layer?.magnificationFilter = .linear
        layer?.minificationFilter = .linear
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func connect(screens paths: [String]) {
        screens = paths.map { _ in Screen() }
        for (index, path) in paths.enumerated() {
            Thread.detachNewThread { [weak self] in
                guard let client = try? RFBClient.connect(socketPath: path) else { return }
                client.onFrame = { [weak self] frame in
                    guard let image = Self.image(from: frame) else { return }
                    let live = !ScreenContent.isBlank(frame)
                    DispatchQueue.main.async { self?.show(image, size: CGSize(width: frame.width, height: frame.height), live: live, from: index) }
                }
                DispatchQueue.main.async {
                    guard let self, self.screens.indices.contains(index) else { client.stop(); return }
                    self.screens[index].client = client
                    client.start()
                    self.window?.makeFirstResponder(self)
                }
            }
        }
    }

    private func show(_ image: CGImage, size: CGSize, live: Bool, from index: Int) {
        guard screens.indices.contains(index) else { return }
        screens[index].image = image
        screens[index].size = size
        screens[index].live = live
        let sharp = screens.count - 1
        let wanted = screens[sharp].live ? sharp : 0
        if wanted != active || wanted == index {
            active = wanted
            layer?.contents = screens[wanted].image
        }
    }

    func disconnect() {
        screens.forEach { $0.client?.stop() }
        screens = []
    }

    nonisolated private static func image(from frame: RFBClient.Frame) -> CGImage? {
        guard frame.width > 0, frame.height > 0,
              let provider = CGDataProvider(data: Data(frame.pixels) as CFData) else { return nil }
        return CGImage(
            width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: frame.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    private func guestPoint(_ event: NSEvent) -> (Int, Int) {
        let p = convert(event.locationInWindow, from: nil)
        let scale = min(bounds.width / frameSize.width, bounds.height / frameSize.height)
        let shown = CGSize(width: frameSize.width * scale, height: frameSize.height * scale)
        let origin = CGPoint(x: (bounds.width - shown.width) / 2, y: (bounds.height - shown.height) / 2)
        let x = (p.x - origin.x) / scale
        let y = frameSize.height - (p.y - origin.y) / scale
        return (Int(min(max(x, 0), frameSize.width - 1)), Int(min(max(y, 0), frameSize.height - 1)))
    }

    private func pointer(_ event: NSEvent, buttons: UInt8? = nil) {
        if let buttons { self.buttons = buttons }
        let (x, y) = guestPoint(event)
        client?.sendPointer(x: x, y: y, buttons: self.buttons)
    }

    override func mouseMoved(with event: NSEvent) { pointer(event) }
    override func mouseDragged(with event: NSEvent) { pointer(event) }
    override func rightMouseDragged(with event: NSEvent) { pointer(event) }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pointer(event, buttons: buttons | 1)
    }
    override func mouseUp(with event: NSEvent) { pointer(event, buttons: buttons & ~1) }
    override func rightMouseDown(with event: NSEvent) { pointer(event, buttons: buttons | 4) }
    override func rightMouseUp(with event: NSEvent) { pointer(event, buttons: buttons & ~4) }
    override func otherMouseDown(with event: NSEvent) { pointer(event, buttons: buttons | 2) }
    override func otherMouseUp(with event: NSEvent) { pointer(event, buttons: buttons & ~2) }

    override func scrollWheel(with event: NSEvent) {
        guard event.scrollingDeltaY != 0 else { return }
        let wheel: UInt8 = event.scrollingDeltaY > 0 ? 8 : 16
        pointer(event, buttons: buttons | wheel)
        pointer(event, buttons: buttons & ~wheel)
    }

    override func keyDown(with event: NSEvent) { key(event, down: true) }
    override func keyUp(with event: NSEvent) { key(event, down: false) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.contains(.command) else { return false }
        key(event, down: true)
        key(event, down: false)
        return true
    }

    private func key(_ event: NSEvent, down: Bool) {
        guard let sym = RFBKeys.keysym(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers) else { return }
        client?.sendKey(sym, down: down)
    }

    override func flagsChanged(with event: NSEvent) {
        let pairs: [(NSEvent.ModifierFlags, UInt32)] = [(.shift, 0xffe1), (.control, 0xffe3), (.option, 0xffe9), (.command, 0xffeb), (.capsLock, 0xffe5)]
        let now = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        for (flag, sym) in pairs where now.contains(flag) != modifiers.contains(flag) {
            client?.sendKey(sym, down: now.contains(flag))
        }
        modifiers = now
    }
}
