import AppKit
import WebKit

// Tabs you aren't using, put to sleep.
//
// A page open in a tab keeps its whole content process — a hundred to three
// hundred megabytes, running its timers, holding its sockets — for as long as
// the tab exists. Twenty tabs is two or three gigabytes spent on the nineteen
// nobody is looking at. So a tab left alone for half an hour gives its page
// back, and keeps what it takes to come back exactly where it was: its
// history, its scroll position, and a picture to show while the page is
// rebuilt underneath (see Tab.sleep).
//
// Some tabs never sleep, because waking them couldn't give back what they
// were doing: the one on screen, pinned tabs (those are put down by hand,
// with ⌘W), a tab playing sound, on a call, sending a download, holding its
// video out in the little window, or holding something typed and not sent.
//
// When macOS says memory is short, the half hour shrinks: to five minutes on
// a warning, to nothing when it is critical.

extension Browser {
    /// How long a tab has to go without being looked at. Half an hour, or
    /// `sleep.after` in seconds — for the bench and the measurements.
    static var sleepAfter: TimeInterval {
        let set = Store.settings.double(forKey: "sleep.after")
        return set > 0 ? set : 30 * 60
    }

    /// Each window watches until it retires.
    func watchForSleep() {
        guard dozing == nil else { return }
        let every = min(60, max(5, Browser.sleepAfter / 4))
        let timer = Timer(timeInterval: every, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepIdle() }
        }
        timer.tolerance = every / 4
        RunLoop.main.add(timer, forMode: .common)
        dozing = timer

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let event = self.pressure?.data else { return }
                let critical = event.contains(.critical)
                self.sleepIdle(within: critical ? 0 : 5 * 60, takePictures: !critical)
            }
        }
        source.resume()
        pressure = source
    }

    func stopWatchingForSleep() {
        dozing?.invalidate()
        dozing = nil
        pressure?.cancel()
        pressure = nil
        idleSleep?.cancel()
    }

    /// Every tab that has gone long enough without being looked at, the one
    /// left longest first.
    func sleepIdle(within given: TimeInterval? = nil, takePictures: Bool = true) {
        guard prefs.sleepsTabs else { return }
        if takePictures, idleSleep != nil { return }
        let wait = given ?? Browser.sleepAfter
        let now = Date()
        // The rows of the other spaces too: parked is not the same as used.
        let idle = (tabs + parkedTabs)
            .filter { now.timeIntervalSince($0.touched) >= wait && awake(because: $0) == nil }
            .sorted { $0.touched < $1.touched }
        if !takePictures {
            idleSleep?.cancel()
            for tab in idle {
                Task { _ = await putToSleep(tab, takePicture: false, automatic: true) }
            }
            return
        }
        guard !idle.isEmpty else { return }
        idleSleep = Task { [weak self] in
            defer { self?.idleSleep = nil }
            for tab in idle {
                guard !Task.isCancelled, let self, prefs.sleepsTabs else { return }
                guard Date().timeIntervalSince(tab.touched) >= wait else { continue }
                _ = await putToSleep(tab, takePicture: true, automatic: true)
            }
        }
    }

    /// Why a tab has to stay awake — nil when nothing keeps it. The clock is
    /// the caller's business; this is everything else.
    func awake(because tab: Tab) -> String? {
        if visibleTabIDs.contains(tab.id) { return "on screen" }
        if tab.pin != nil { return "pinned" }
        if tab.bench { return "a bench tab" }
        if tab.isBlank { return "blank" }
        if tab.asleep { return "already asleep" }
        guard let web = tab.built else { return "no page" }
        if tab.loading { return "still loading" }
        if tab.noisy { return "playing sound" }
        if tab.floating || floating == tab.id { return "its video is out" }
        if web.cameraCaptureState != .none || web.microphoneCaptureState != .none { return "on a call" }
        if #available(macOS 15.4, *), ExtensionCapture.screen(web) { return "recording the screen" }
        if downloading.contains(where: { $0.webView === web }) { return "downloading" }
        if heldDialogs[tab.id]?.isEmpty == false || paneQuestions.contains(where: { $0.tab == tab.id }) {
            return "a question waiting"
        }
        // A sign-in window hands its answer back to the page that opened it.
        if let pair = activeSplit {
            if tabs.contains(where: { pair.contains($0.id) && $0.opener == tab.id }) {
                return "the page on screen came from it"
            }
        } else if active?.opener == tab.id {
            return "the page on screen came from it"
        }
        return nil
    }

    /// Asks the page whether it holds anything typed, pictures it, then lets
    /// it go — looking again at each step, since each takes a moment and you
    /// may have gone back to the tab in the meantime.
    func sleep(_ tab: Tab, done: ((String) -> Void)? = nil) {
        if let reason = awake(because: tab) {
            done?(reason)
            return
        }
        Task {
            let reason = await putToSleep(tab, takePicture: true, automatic: false)
            done?(reason)
        }
    }

    private func putToSleep(_ tab: Tab, takePicture: Bool, automatic: Bool) async -> String {
        let touched = tab.touched, address = tab.address
        let pageID = tab.built.map(ObjectIdentifier.init)
        func changed() -> String? {
            guard !Task.isCancelled, !automatic || (dozing != nil && prefs.sleepsTabs),
                  tab.delegate === self, tab.built.map(ObjectIdentifier.init) == pageID,
                  tab.address == address, tab.touched == touched else { return "page changed" }
            return awake(because: tab)
        }
        if let reason = changed() { return reason }
        guard let typed = await sleepReply(tab.unsaved) else { return "page did not answer" }
        if typed { return "holding something typed" }
        if let reason = changed() { return reason }
        var picture: Data?
        if takePicture, !takingSleepPicture {
            takingSleepPicture = true
            picture = await sleepReply { finish in
                tab.snapshot { [weak self] image in
                    self?.takingSleepPicture = false
                    finish(image)
                }
            } ?? nil
            if let reason = changed() { return reason }
        }
        tab.sleep(picture: picture)
        return "asleep"
    }

    /// A page that stops answering must not hold up the other tabs in its window.
    private func sleepReply<Value>(_ ask: (@escaping (Value) -> Void) -> Void) async -> Value? {
        await withCheckedContinuation { continuation in
            var pending: CheckedContinuation<Value?, Never>? = continuation
            func finish(_ value: Value?) {
                pending?.resume(returning: value)
                pending = nil
            }
            ask { finish($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish(nil) }
        }
    }
}
