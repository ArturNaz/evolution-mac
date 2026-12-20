import AppKit
import MetalKit

/// The Metal view with camera controls: drag = pan, scroll / pinch = zoom (around the cursor),
/// WASD / arrows = pan. Other keys go to `onKey` (the app decides what they do).
public final class WorldMTKView: MTKView {
    /// Owned by the view (MTKView.delegate is weak).
    public var renderer: Renderer?
    /// Key presses not used by the camera (characters, lowercased). Return true if handled.
    public var onKey: ((String) -> Bool)?

    public override var acceptsFirstResponder: Bool { true }
    public override var isFlipped: Bool { true } // y down, like the world

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    public override func mouseDragged(with event: NSEvent) {
        renderer?.camera.pan(by: CGSize(width: event.deltaX, height: event.deltaY))
    }

    public override func scrollWheel(with event: NSEvent) {
        guard let r = renderer else { return }
        let p = convert(event.locationInWindow, from: nil)
        if event.hasPreciseScrollingDeltas && event.modifierFlags.isDisjoint(with: [.command, .option]) && event.phase != [] {
            // Trackpad two-finger scroll pans; pinch (magnify) zooms
            r.camera.pan(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
        } else {
            let factor = Float(exp(Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)))
            r.camera.zoom(by: factor, at: p, view: bounds.size)
        }
    }

    public override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        renderer?.camera.zoom(by: Float(1 + event.magnification), at: p, view: bounds.size)
    }

    public override func keyDown(with event: NSEvent) {
        guard let r = renderer else { return super.keyDown(with: event) }
        let step = CGFloat(60)
        switch event.keyCode {
        case 123: r.camera.pan(by: CGSize(width: step, height: 0)); return // ←
        case 124: r.camera.pan(by: CGSize(width: -step, height: 0)); return // →
        case 125: r.camera.pan(by: CGSize(width: 0, height: -step)); return // ↓
        case 126: r.camera.pan(by: CGSize(width: 0, height: step)); return // ↑
        default: break
        }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch key {
        case "w": r.camera.pan(by: CGSize(width: 0, height: step))
        case "s": r.camera.pan(by: CGSize(width: 0, height: -step))
        case "a": r.camera.pan(by: CGSize(width: step, height: 0))
        case "d": r.camera.pan(by: CGSize(width: -step, height: 0))
        case "f": r.fit(self)
        case "=", "+": r.camera.zoom(by: 1.25, at: CGPoint(x: bounds.midX, y: bounds.midY), view: bounds.size)
        case "-": r.camera.zoom(by: 0.8, at: CGPoint(x: bounds.midX, y: bounds.midY), view: bounds.size)
        default:
            if onKey?(key) != true { super.keyDown(with: event) }
        }
    }
}
