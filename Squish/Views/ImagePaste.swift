import AppKit
import SwiftUI

/// Answers Edit ▸ Paste for the main window when nothing nearer the focus
/// does. It sits at the end of the window's responder chain, so a text field
/// being edited still pastes text.
final class ImagePasteResponder: NSResponder, NSMenuItemValidation {
    weak var runner: JobRunner?
    weak var settings: SquishSettings?
    weak var window: NSWindow?

    private var canPaste: Bool {
        // A sheet's own Paste would otherwise fall through to the window beneath it.
        guard let runner, window?.attachedSheet == nil else { return false }
        return runner.canPasteImages()
    }

    @objc func paste(_ sender: Any?) {
        guard canPaste, let runner, let settings, runner.pasteImages(settings: settings) else {
            NSSound.beep()
            return
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(paste(_:)) ? canPaste : true
    }

    func attach(to window: NSWindow?) {
        guard window !== self.window else { return }
        if let old = self.window, old.nextResponder === self {
            old.nextResponder = nextResponder
        }
        nextResponder = nil
        self.window = window
        guard let window else { return }
        nextResponder = window.nextResponder
        window.nextResponder = self
    }
}

/// Puts an `ImagePasteResponder` on the window this view is in.
private struct ImagePasteInstaller: NSViewRepresentable {
    let runner: JobRunner
    let settings: SquishSettings

    final class HostView: NSView {
        let responder = ImagePasteResponder()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            responder.attach(to: window)
        }
    }

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        view.responder.runner = runner
        view.responder.settings = settings
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        view.responder.runner = runner
        view.responder.settings = settings
    }
}

extension View {
    /// Edit ▸ Paste squishes the images on the pasteboard, as a drop does.
    func pastingImages(into runner: JobRunner, settings: SquishSettings) -> some View {
        background { ImagePasteInstaller(runner: runner, settings: settings) }
    }
}
