import AppKit
import Carbon.HIToolbox
import SwiftUI

func logRow(_ r: Row, before: String, clock: Double) {
    let rewrite = !before.isEmpty && !r.english.lowercased().hasPrefix(before.lowercased())
    print(String(format: "%.2f #%d %@ spoken %.1f-%.1f shown at %.1f %@%@ %@", Date().timeIntervalSince1970, r.id, r.lang.rawValue, r.start, r.end, clock,
                 r.translated ? "DONE" : "....", rewrite ? " REWRITE" : "", r.english))
}

/// Can sit anywhere, also partly past the screen edge, because most of it is clear.
final class BoxPanel: NSPanel {
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}

/// Lets the first click work even though the video app stays in front.
final class ClickThroughHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine = Engine()
    let layout = Layout()
    var panel: BoxPanel!
    var item: NSStatusItem!
    var transcript: NSWindow?
    private let height = 420.0

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = BoxPanel(contentRect: .init(x: 0, y: 0, width: 580, height: height),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        let host = ClickThroughHost(rootView: BoxView(engine: engine, layout: layout))
        host.sizingOptions = []   // the user sets the size, not the text
        panel.contentView = host
        layout.dropped = { [unowned self] in settle() }
        layout.hide = { [unowned self] in if panel.isVisible { toggle() } }
        layout.transcript = { [unowned self] in showTranscript() }
        layout.flipped = UserDefaults.standard.bool(forKey: "flipped")
        let restored = panel.setFrameUsingName("sotto")
        panel.setFrameAutosaveName("sotto")
        if !restored || !grabbable { recentre() }
        panel.orderFrontRegardless()

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "captions.bubble", accessibilityDescription: "Sotto")
        let menu = NSMenu()
        for (title, action) in [("Show or Hide (⌃⌥S)", #selector(toggle)), ("Transcript…", #selector(showTranscript)),
                                ("Move to Bottom Centre", #selector(recentre))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        menu.addItem(withTitle: "Sotto \(version)", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Get Updates…", action: #selector(updates), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Sotto", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu

        hotKey()
        // A click in any other app closes the language list and the settings.
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [layout] _ in layout.menu = false; layout.settings = false }
        AudioTap.onOutputChange { [engine] in Task { @MainActor in if engine.running { engine.start() } } }
        if let i = CommandLine.arguments.firstIndex(of: "--debug"), CommandLine.arguments.count > i + 1 {
            debug(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
        if CommandLine.arguments.contains("--log") { log() }
        engine.start()
    }

    private func log() {
        setvbuf(stdout, nil, _IOLBF, 0)
        debugSub = engine.$status.removeDuplicates().sink { if let s = $0 { print("status:", s) } }
        engine.onRow = logRow
        engine.onSwitch = { print(String(format: "AUTO -> %@ at %.1f", $0.name, $1)) }
    }

    /// Clicking the app again brings the box back.
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !panel.isVisible { toggle() }
        if !grabbable { recentre() }
        return false
    }

    /// Control-Option-S from any app. This old call needs no special permission.
    private func hotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            let app = Unmanaged<AppDelegate>.fromOpaque(me!).takeUnretainedValue()
            MainActor.assumeIsolated { app.toggle() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x534F5454, id: 1),
                            GetApplicationEventTarget(), 0, &ref)
    }

    @objc func toggle() {
        if panel.isVisible { panel.orderOut(nil); engine.stop() } else { panel.orderFrontRegardless(); engine.start() }
    }

    @objc func updates() { NSWorkspace.shared.open(URL(string: "https://github.com/arpitjainnn14/sotto/releases/latest")!) }

    @objc func showTranscript() {
        if transcript == nil {
            let w = NSWindow(contentRect: .init(x: 0, y: 0, width: 540, height: 560),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "Transcript"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: TranscriptView(engine: engine))
            w.center()
            transcript = w
        }
        NSApp.activate()
        transcript?.makeKeyAndOrderFront(nil)
    }

    /// The part of the window with the words in it.
    private var box: NSRect {
        let f = panel.frame, h = layout.boxHeight
        return NSRect(x: f.minX, y: layout.flipped ? f.maxY - h : f.minY, width: f.width, height: h)
    }
    private var grabbable: Bool {
        NSScreen.screens.contains { let i = $0.visibleFrame.intersection(box); return i.width > 60 && i.height > 20 }
    }
    /// In the top half of the screen the controls open downwards. The box itself does not move.
    func settle() {
        let b = box
        guard let s = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: b.midX, y: b.midY)) }) else { return }
        let flip = b.midY > s.frame.midY
        guard flip != layout.flipped else { return }
        layout.flipped = flip
        UserDefaults.standard.set(flip, forKey: "flipped")
        panel.setFrameOrigin(.init(x: b.minX, y: flip ? b.maxY - height : b.minY))
    }
    @objc func recentre() {
        guard let s = NSScreen.main?.visibleFrame else { return }
        layout.flipped = false
        UserDefaults.standard.set(false, forKey: "flipped")
        panel.setFrame(.init(x: s.midX - 290, y: s.minY + 20, width: 580, height: height), display: true)
        panel.orderFrontRegardless()
    }

    func applicationWillTerminate(_ n: Notification) { engine.stop() }

    // MARK: debug

    private var debugSub: Any?
    /// Prints status and lines, and saves pictures of the box. Also opens the settings and transcript once, to be looked at.
    private func debug(to dir: URL) {
        log()
        func shot(_ v: NSView?, _ name: String) {
            guard let v, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        var n = 0
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [unowned self] _ in
            MainActor.assumeIsolated {
                n += 1
                if n % 3 == 0 { shot(panel.contentView, "box\(n)") }
                if n == 13 { layout.settings = true }
                if n == 15 { shot(panel.contentView, "settings"); layout.settings = false }
                if n == 16 || n == 18 {   // the language list, also at the smallest width. Closed soon, as any click elsewhere closes it.
                    let name = n == 16 ? "menu" : "menu-narrow", old = panel.frame
                    if n == 18 { panel.setContentSize(.init(width: 380, height: old.height)) }
                    layout.menu = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in
                        print(name, "open:", layout.menu); shot(panel.contentView, name)
                        layout.menu = false; panel.setFrame(old, display: true)
                    }
                }
                if n == 20 {   // drop the box near the top, check it stays put, then put it back
                    let old = panel.frame
                    panel.setFrameOrigin(.init(x: old.minX, y: 700))
                    let before = box; settle(); print("flip:", layout.flipped, "box moved by", box.minY - before.minY)
                    layout.settings = true
                }
                if n == 21 { print("menu:", item.menu!.items.map(\.title).joined(separator: " | ")) }
                if n == 44 { layout.hide(); print("after X: visible", panel.isVisible, "listening", engine.running, "transcript lines", engine.history.count) }
                if n == 22 { shot(panel.contentView, "flipped"); layout.settings = false; recentre() }
                if n == 40 { showTranscript() }
                if n == 42 { shot(transcript?.contentView, "transcript"); transcript?.close(); try? srt(engine.history).write(to: dir.appendingPathComponent("out.srt"), atomically: true, encoding: .utf8) }
            }
        }
    }
}

@main struct Main {
    @MainActor static func main() {
        let args = CommandLine.arguments
        // Test mode: Sotto --file movie.wav ja 30      (or auto in place of ja)
        if let i = args.firstIndex(of: "--file"), args.count > i + 3 {
            setvbuf(stdout, nil, _IOLBF, 0)
            let engine = Engine()
            engine.audioFile = URL(fileURLWithPath: args[i + 1])
            engine.choice = Lang(rawValue: args[i + 2])
            engine.onRow = logRow
            engine.onSwitch = { print(String(format: "AUTO -> %@ at %.1f", $0.name, $1)) }
            let sub = engine.$status.sink { s in if let s { print("status:", s) } }
            engine.start()
            RunLoop.main.run(until: Date().addingTimeInterval(Double(args[i + 3]) ?? 30))
            sub.cancel()
            exit(0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
