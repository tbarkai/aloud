import AppKit
import WebKit

/// One reader window, reused for every selection. Shows the server's web UI
/// in embed mode under a native toolbar, and pushes the selected text into it.
@MainActor
final class ReaderWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    let window: NSWindow
    /// True while the window is on screen for the user, not just kept there unseen.
    var isShown: Bool { window.isVisible && !unseen }
    /// The window is on screen but invisible, for reading in the background.
    /// WebKit stops the audio of a page whose window is off screen once it has
    /// sat idle, and a later read is then silent, so the page is never played hidden.
    /// It stays that way between reads for the same reason.
    private var unseen = false
    private let webView: WKWebView
    private let settings: Settings
    private let toolbar = ReaderToolbar()
    private let progressLine = ProgressLine()
    private var pageLoaded = false
    private var loadingReader = false
    private var server: ServerEndpoint?
    private var pending: (text: String, markdown: Bool)?
    /// Playback state as the page reports it, for controls outside the window.
    var onPlaybackChange: ((_ playing: Bool, _ canPlay: Bool) -> Void)?
    /// Called before the window is shown to the user, whoever asked for it:
    /// an error opens it too.
    var onShow: (() -> Void)?

    init(settings: Settings) {
        self.settings = settings
        let config = WKWebViewConfiguration()
        // Start reading as soon as text arrives, without a click in the page.
        config.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: .zero, configuration: config)
        // Match the page background while it loads, instead of flashing white in dark mode.
        webView.underPageBackgroundColor = .textBackgroundColor

        window = ReaderNSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
            // Full-size content: the page runs under the toolbar and scrolls beneath its glass.
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Aloud"
        window.titleVisibility = .hidden
        window.toolbar = toolbar.toolbar
        window.toolbarStyle = .unified
        // Text scrolling under the glass marks the edge; a separator line would double it.
        window.titlebarSeparatorStyle = .none
        let container = NSView()
        for view in [webView, progressLine] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        window.contentView = container
        let contentTop = (window.contentLayoutGuide as! NSLayoutGuide).topAnchor
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            // Centered on the toolbar's bottom edge.
            progressLine.centerYAnchor.constraint(equalTo: contentTop),
            progressLine.heightAnchor.constraint(equalToConstant: 2),
            progressLine.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            progressLine.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("ReaderWindow")
        if !window.setFrameUsingName("ReaderWindow") { window.center() }
        super.init()
        window.delegate = self
        webView.navigationDelegate = self

        webView.configuration.userContentController.add(self, name: "reader")

        toolbar.onTogglePlay = { [weak self] in self?.togglePlay() }
        toolbar.onSpeedChange = { [weak self] speed in
            self?.webView.callAsyncJavaScript(
                "readerSetSpeed(v)", arguments: ["v": speed], in: nil, in: .page
            ) { _ in }
        }
    }

    // The page reports playback state on every change; the toolbar mirrors it.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let state = message.body as? [String: Any] else { return }
        toolbar.update(
            playing: state["playing"] as? Bool ?? false,
            canPlay: state["canPlay"] as? Bool ?? false,
            speed: (state["speed"] as? NSNumber)?.doubleValue ?? settings.defaultSpeed,
            message: state["message"] as? String ?? ""
        )
        let progress = (state["progress"] as? NSNumber)?.doubleValue ?? 0
        let playing = state["playing"] as? Bool ?? false
        progressLine.setProgress(progress)
        onPlaybackChange?(playing, state["canPlay"] as? Bool ?? false)
    }

    func togglePlay() {
        guard pageLoaded else { return }
        webView.evaluateJavaScript("togglePlay()")
    }

    /// Stops reading and goes back to the start of the text, which stays.
    func stop() {
        guard pageLoaded else { return }
        webView.evaluateJavaScript("pause(); if (sentences.length) jumpTo(0)")
    }

    func show() {
        onShow?()
        setUnseen(false)
        window.bringToFront()
    }

    private func setUnseen(_ on: Bool) {
        guard on != unseen else { return }
        unseen = on
        (window as? ReaderNSWindow)?.refusesFocus = on
        window.alphaValue = on ? 0 : 1
        window.ignoresMouseEvents = on
        window.hasShadow = !on
        // Above other windows so none can cover it, which WebKit treats as hidden;
        // on every Space, another app's full-screen one included, for the same
        // reason; and out of Mission Control and ⌘`.
        window.level = on ? .floating : .normal
        window.collectionBehavior =
            on ? [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle] : []
    }

    /// Queues `text` to be read; call `serverReady(at:)` after to deliver it.
    /// Markdown is cleaned up by the server before reading. With `showWindow`
    /// false a window the user has open stays as it is, and a closed or
    /// minimized one is put on screen unseen.
    func read(_ text: String, markdown: Bool = false, showWindow: Bool = true) {
        pending = (text, markdown)
        if showWindow {
            show()
        } else if !window.isVisible {
            setUnseen(true)
            // A minimized window is off screen too, and ordering it front leaves it in the Dock.
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.orderFrontRegardless()
        }
    }

    /// Loads the page from `server` if it isn't already, then reads any queued text.
    func serverReady(at server: ServerEndpoint) {
        if server == self.server, pageLoaded {
            deliverPending()
            return
        }
        // A restarted server listens somewhere else, so a page from the old one
        // is dead. Queued text waits for the new page.
        guard server != self.server || !loadingReader else { return }
        self.server = server
        pageLoaded = false
        loadingReader = true
        var components = URLComponents(url: server.url, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "embed", value: "1")]
        let request = URLRequest(url: components.url!)
        Task {
            await webView.configuration.websiteDataStore.httpCookieStore.setCookie(server.cookie)
            webView.load(request)
        }
    }

    func showMessage(_ message: String) {
        pageLoaded = false
        loadingReader = false
        toolbar.update(playing: false, canPlay: false, speed: settings.defaultSpeed, message: "")
        progressLine.setProgress(0)
        onPlaybackChange?(false, false)
        let escaped = message
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        webView.loadHTMLString(
            """
            <body style="font: 14px -apple-system; color: #6b7280; display: grid;
              place-items: center; height: 90vh; margin: 0">\(escaped)</body>
            """,
            baseURL: nil
        )
        show()
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        // A file dropped outside the page's drop handling would replace the reader.
        decisionHandler(action.request.url?.isFileURL == true ? .cancel : .allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let server, webView.url?.port == server.url.port else { return }
        loadingReader = false
        pageLoaded = true
        webView.evaluateJavaScript("syncApp()")
        deliverPending()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        loadFailed(error)
    }

    private func loadFailed(_ error: Error) {
        // A navigation we replaced ourselves (e.g. by showMessage) reports as cancelled.
        if (error as NSError).code == NSURLErrorCancelled { return }
        showMessage(error.localizedDescription)
    }

    private func deliverPending() {
        guard let (text, markdown) = pending else { return }
        pending = nil
        // Voice and default speed are read now, so a new text always starts
        // from the current settings rather than the last text's speed.
        webView.callAsyncJavaScript(
            "await readerLoad(text, settings, markdown)",
            arguments: [
                "text": text,
                "settings": ["voice": settings.voice, "speed": settings.defaultSpeed],
                "markdown": markdown,
            ],
            in: nil, in: .page
        ) { _ in }
    }

    func clear() {
        pending = nil
        guard pageLoaded else { return }
        webView.evaluateJavaScript("readerClear()")
    }

    func setVoice(_ voice: String) {
        guard pageLoaded else { return }
        webView.callAsyncJavaScript("readerSetVoice(v)", arguments: ["v": voice], in: nil, in: .page) { _ in }
    }

    func windowWillClose(_ notification: Notification) {
        // Stop reading when the window goes away; the page stays loaded for next time.
        webView.evaluateJavaScript("pause()")
    }
}

/// The reader's window, which takes no keyboard focus while it is unseen:
/// keys typed into an invisible window would go nowhere the user can see.
final class ReaderNSWindow: NSWindow {
    var refusesFocus = false
    override var canBecomeKey: Bool { !refusesFocus && super.canBecomeKey }
    override var canBecomeMain: Bool { !refusesFocus && super.canBecomeMain }
}

extension NSWindow {
    /// Shows the window in front with keyboard focus.
    func bringToFront() {
        AppActivation.activate()
        makeKeyAndOrderFront(nil)
        // Ordered front even if activation is slow or refused, so the window
        // never opens hidden behind the app the user came from.
        orderFrontRegardless()
    }
}

@MainActor
enum AppActivation {
    /// Until then, a reopen event comes from our own activation request
    /// rather than from the user, and must not open the reader.
    static var ownReopenUntil = Date.distantPast

    static func activate() {
        guard !NSApp.isActive else { return }
        // macOS refuses NSApp.activate() from a background menu bar app, even
        // right after a click on its menu bar icon. Asking Launch Services to
        // open the app, as `open -a` does, is honored.
        ownReopenUntil = Date().addingTimeInterval(1)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
    }
}
