import AppKit
import SwiftUI

/// `Derust --snapshot out.png`: scans, renders the panel to a PNG, and quits.
/// Use it to check the UI without opening the menu bar panel.
@MainActor
enum Snapshot {
    static func run(store: Store, to url: URL) {
        Task { @MainActor in
            store.scan()
            while store.isScanning || store.isMeasuring {
                try? await Task.sleep(for: .milliseconds(200))
            }
            // An off-screen window renders native controls, which ImageRenderer cannot.
            let view = NSHostingView(rootView: ContentView().environment(store))
            view.frame.size = view.fittingSize
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.contentView = view
            window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(500))
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
            }
            NSApplication.shared.terminate(nil)
        }
    }
}
