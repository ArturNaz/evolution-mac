import SwiftUI
import AppKit
import MetalKit
import Core
import Render

@main
struct EvolutionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = SimController()

    var body: some Scene {
        WindowGroup("Evolution") {
            HStack(spacing: 0) {
                ZStack {
                    WorldView(controller: controller)
                    VStack(alignment: .leading) {
                        HUD(controller: controller)
                        Spacer()
                        if controller.showMinimap { Minimap(controller: controller) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                if controller.showPanel { Panel(controller: controller) }
            }
            .modifier(HandbookOpener(controller: controller))
            .frame(minWidth: 800, minHeight: 500)
            .background(Color.black)
        }
        Window("Справочник", id: "handbook") {
            Handbook(controller: controller)
        }
        .defaultSize(width: 980, height: 720)
    }
}

/// Opens the handbook window when the controller asks for it (key I).
struct HandbookOpener: ViewModifier {
    @ObservedObject var controller: SimController
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onChange(of: controller.handbookRequests) { openWindow(id: "handbook") }
    }
}

/// Launched via `swift run` there is no app bundle: make it a normal foreground app.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ctrl+C / kill from a terminal: quit normally so the run gets saved
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        // Debug: EVO_UI_SNAPSHOT=/path.png saves the window's SwiftUI layer (panel, minimap) after 4 s
        if let path = ProcessInfo.processInfo.environment["EVO_UI_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                let title = ProcessInfo.processInfo.environment["EVO_UI_WINDOW"] // e.g. "Справочник"
                guard let view = NSApp.windows.first(where: { $0.isVisible && (title == nil || $0.title == title) })?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    FileHandle.standardError.write("snapshot: window/view not found\n".data(using: .utf8)!)
                    return
                }
                view.cacheDisplay(in: view.bounds, to: rep)
                do {
                    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                } catch {
                    FileHandle.standardError.write("snapshot failed: \(error)\n".data(using: .utf8)!)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Hosts the Metal view inside SwiftUI and wires it to the controller.
struct WorldView: NSViewRepresentable {
    let controller: SimController

    func makeNSView(context: Context) -> WorldMTKView {
        let view = WorldMTKView()
        if let renderer = Renderer(view: view, simulation: controller.currentSimulation) {
            view.renderer = renderer
            controller.attach(renderer)
        }
        view.onKey = { [weak controller] key in controller?.handleKey(key) ?? false }
        return view
    }

    func updateNSView(_ view: WorldMTKView, context: Context) {}
}
