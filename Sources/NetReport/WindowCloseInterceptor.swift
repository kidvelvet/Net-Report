//
// Net Report - a macOS application for running a local amateur radio net.
// Copyright (C) 2026  kidvelvet (W7SKW)
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.
//

import SwiftUI
import AppKit

/// Makes the main window's red close button quit the app, asking first if that
/// would lose anything, instead of just hiding the window.
///
/// By default macOS keeps an app running with no windows, so closing Net Report
/// left it alive in the Dock and quitting meant right-clicking its icon. Rather
/// than set `applicationShouldTerminateAfterLastWindowClosed` — which closes the
/// window *first* and would leave the app running windowless if the user
/// cancelled the quit — this intercepts the close itself: the window stays
/// exactly as it was unless the user confirms.
///
/// Attach with `.background(WindowCloseInterceptor())` inside the main window
/// only; auxiliary windows (Announcements, Databases) keep normal close
/// behaviour.
struct WindowCloseInterceptor: NSViewRepresentable {

    func makeCoordinator() -> CloseProxy { CloseProxy() }

    func makeNSView(context: Context) -> NSView {
        let view = WindowAttachingView()
        // Capture only the coordinator: a SwiftUI Context isn't documented to
        // stay valid outside this call, and holding it would drag the whole
        // environment along with it.
        let proxy = context.coordinator
        view.onUpdate = { window in
            // A sheet turns off Quit, and the check-in window is one: it is up
            // for most of a net. A notice on a sheet is another.
            var sheet = window.attachedSheet
            while let each = sheet {
                each.preventsApplicationTerminationWhenModal = false
                sheet = each.attachedSheet
            }
            // Keep whatever delegate SwiftUI installed and forward everything
            // except the one method we care about.
            guard window.delegate !== proxy else { return }
            proxy.forwardee = window.delegate
            window.delegate = proxy
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    /// Hand the window back to SwiftUI's delegate if this view goes away, so the
    /// window is never left with a dangling or absent delegate.
    static func dismantleNSView(_ nsView: NSView, coordinator: CloseProxy) {
        if nsView.window?.delegate === coordinator {
            nsView.window?.delegate = coordinator.forwardee
        }
        coordinator.forwardee = nil
    }
}

/// A view whose only job is to tell us which window it landed in, then and at
/// each of that window's updates.
///
/// Once is not enough: SwiftUI installs its own delegate after this view
/// arrives, which silently put the close button back to hiding the window. An
/// update follows every event, so ours is back before the next click.
private final class WindowAttachingView: NSView {
    var onUpdate: ((NSWindow) -> Void)?
    private var clicks: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didUpdateNotification, object: nil)
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        guard let window else { return }
        onUpdate?(window)
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidUpdate), name: NSWindow.didUpdateNotification, object: window)
        // macOS greys the close button out while a sheet is up, and won't have
        // it enabled, so a click there is acted on here instead.
        clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak window] event in
            guard let window, event.window === window, window.attachedSheet != nil,
                  let button = window.standardWindowButton(.closeButton),
                  button.bounds.contains(button.convert(event.locationInWindow, from: nil)) else { return event }
            // Not from inside the click: quitting may put a question up. The
            // click is still passed on, or macOS ignores the button's next one.
            NSApplication.shared.perform(#selector(NSApplication.terminate), with: nil, afterDelay: 0)
            return event
        }
    }

    @objc private func windowDidUpdate(_ notification: Notification) {
        if let window { onUpdate?(window) }
    }
}

/// Window delegate that turns "close the last main window" into "quit the app",
/// forwarding every other delegate message to SwiftUI's own delegate.
final class CloseProxy: NSObject, NSWindowDelegate {
    /// SwiftUI's delegate, which still needs to see everything else.
    ///
    /// Held **strongly** on purpose. `NSWindow.delegate` is a weak property, so
    /// installing this proxy drops the window's only reference to SwiftUI's
    /// delegate. AppKit also caches which optional delegate methods the delegate
    /// answers to at the moment it is installed — so if the forwardee were weak
    /// and later deallocated, AppKit would still send those messages and the
    /// process would die on `doesNotRecognizeSelector:`. `dismantleNSView`
    /// clears this, so the reference can't outlive the view.
    var forwardee: NSWindowDelegate?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Should more than one main window ever be open, closing one should
        // just close it. Identify siblings by the delegate
        // type actually installed on them rather than by title, which any
        // auxiliary window could collide with.
        let siblings = NSApplication.shared.windows.filter {
            $0 !== sender && $0.isVisible && $0.delegate is CloseProxy
        }
        guard siblings.isEmpty else { return true }

        // The app delegate asks if anything would be lost. Returning false leaves
        // the window untouched; otherwise the app terminates anyway.
        NSApplication.shared.terminate(nil)
        return false
    }

    // MARK: - Transparent forwarding

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (forwardee?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        guard let forwardee, forwardee.responds(to: aSelector) else { return nil }
        return forwardee
    }
}
