import AppKit
import NaturalLanguage
import SwiftUI

/// Where the box is and what is open. Shared by the window and its content.
final class Layout: ObservableObject {
    @Published var flipped = false        // near the top of the screen the controls go under the box
    @Published var settings = false { didSet { if settings { menu = false } } }
    @Published var menu = false { didSet { if menu { settings = false } } }   // the language list
    @Published var hover = false
    var boxHeight = 40.0
    var dropped: () -> Void = {}          // called when a drag ends
    var transcript: () -> Void = {}
    var hide: () -> Void = {}
}

extension Color { static let sotto = Color(red: 1, green: 0.824, blue: 0.247) }

/// Drag this to move the box, or to change its width. Plain AppKit, because SwiftUI swallows window drags.
struct DragArea: NSViewRepresentable {
    enum Kind { case move, width }
    let kind: Kind
    let layout: Layout
    final class Area: NSView {
        var kind = Kind.move
        var layout: Layout?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: kind == .move ? .openHand : .resizeLeftRight) }
        private var from: (mouse: NSPoint, frame: NSRect)?
        override func mouseDown(with event: NSEvent) { if let w = window { from = (NSEvent.mouseLocation, w.frame) } }
        override func mouseDragged(with event: NSEvent) {
            guard let from, let w = window else { return }
            let now = NSEvent.mouseLocation
            var f = from.frame
            if kind == .move { f.origin.x += now.x - from.mouse.x; f.origin.y += now.y - from.mouse.y }
            else { f.size.width = min(1200, max(380, f.width + now.x - from.mouse.x)) }
            w.setFrame(f, display: true)
        }
        override func mouseUp(with event: NSEvent) { from = nil; layout?.dropped() }
    }
    func makeNSView(context: Context) -> Area { let a = Area(); a.kind = kind; a.layout = layout; return a }
    func updateNSView(_ a: Area, context: Context) {}
}

/// Some speech has no clear full stops, so one row can hold two sentences.
func onePerLine(_ text: String) -> String {
    let t = NLTokenizer(unit: .sentence)
    t.string = text
    return t.tokens(for: text.startIndex..<text.endIndex)
        .map { text[$0].trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
}

/// The black area is only as tall as the words. The rest of the window is clear and lets clicks through.
struct BoxView: View {
    @ObservedObject var engine: Engine
    @ObservedObject var layout: Layout
    @AppStorage("textSize") private var size = 20.0
    @AppStorage("background") private var background = 70.0
    @AppStorage("lines") private var lines = 2
    @AppStorage("showOriginal") private var showOriginal = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var open: Bool { layout.hover || layout.settings || layout.menu || !engine.running }

    var body: some View {
        VStack(spacing: 0) {
            if !layout.flipped { Spacer(minLength: 0) }
            VStack(spacing: 0) {
                if layout.flipped {
                    box
                    if open { toolbar.padding(.top, 6) }
                    if layout.settings { settings.padding(.top, 6) }
                    if layout.menu { languages.padding(.top, 6) }
                } else {
                    if layout.settings { settings.padding(.bottom, 6) }
                    if layout.menu { languages.padding(.bottom, 6) }
                    if open { toolbar.padding(.bottom, 6) }
                    box
                }
            }
            .contentShape(Rectangle())
            .onHover { layout.hover = $0 }
            if layout.flipped { Spacer(minLength: 0) }
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    // MARK: words

    private var box: some View {
        VStack(alignment: .leading, spacing: 8) {
            words.allowsHitTesting(false)
            if engine.needs != nil {
                chip("Open Settings", true) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension")!)
                }
                .padding(.leading, 24)
            }
        }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(.black.opacity(background / 100))
                    DragArea(kind: .move, layout: layout)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if open {
                    ZStack {
                        Image(systemName: "arrow.left.and.right").font(.system(size: 10, weight: .semibold)).opacity(0.75).allowsHitTesting(false)
                        DragArea(kind: .width, layout: layout)
                    }
                    .frame(width: 26, height: 24).help("Drag to change the width")
                }
            }
            .onGeometryChange(for: Double.self) { $0.size.height } action: { layout.boxHeight = $0 }
    }

    @ViewBuilder private var words: some View {
        let rows = Array(engine.rows.filter { !$0.english.isEmpty }.suffix(lines))
        if rows.isEmpty {
            HStack(spacing: 10) {
                if engine.running { Meter(engine: engine) }
                Text(engine.status ?? "Listening").font(.system(size: 13, weight: .medium)).opacity(0.85)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.trailing, open ? 20 : 0)   // room for the width arrows
        } else {
            VStack(alignment: .leading, spacing: size * 0.35) {
                ForEach(rows) { r in
                    line(r, current: r.id == rows.last?.id)
                        .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: rows.map(\.id))
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// One sentence on its own line. The yellow bar marks the newest one.
    private func line(_ r: Row, current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if showOriginal, r.lang != .en {
                Text(r.original).font(.system(size: size * 0.68)).opacity(current ? 0.75 : 0.5)
            }
            Text(onePerLine(r.english)).font(.system(size: size, weight: .semibold)).opacity(current ? 1 : 0.6)
        }
        .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14)
        .overlay(alignment: .leading) {
            Capsule().fill(current ? Color.sotto : .clear).frame(width: 4).padding(.vertical, 3)
        }
    }

    // MARK: controls

    private var toolbar: some View {
        HStack(spacing: 2) {
            Button { layout.menu.toggle() } label: {
                HStack(spacing: 8) {
                    if engine.running { Meter(engine: engine) }
                    Text(languageLabel).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).opacity(0.75)
                        .rotationEffect(.degrees(layout.menu ? 180 : 0))
                }
                .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Change the language").accessibilityLabel("Language: \(languageLabel)")
            Spacer(minLength: 8)
            tool(engine.running ? "pause.fill" : "play.fill", engine.running ? "Pause" : "Start") { engine.running ? engine.stop() : engine.start() }
            tool("text.quote", "Transcript") { layout.transcript() }
            tool("slider.horizontal.3", "Settings", on: layout.settings) { layout.settings.toggle() }
            tool("xmark", "Hide Sotto") { layout.hide() }
        }
        .padding(4)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12))
    }

    private var languageLabel: String {
        if let c = engine.choice { return c.name }
        return engine.current.map { "Auto: \($0.name)" } ?? "Auto"
    }

    private func tool(_ symbol: String, _ name: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 32, height: 28)
                .foregroundStyle(on ? Color.sotto : .white).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name)
    }

    // MARK: language list

    private var languages: some View {
        VStack(spacing: 0) {
            language("Auto", note: "Finds the language", on: engine.choice == nil) { engine.choice = nil }
            Divider().overlay(.white.opacity(0.15)).padding(.vertical, 4)
            ForEach(Lang.allCases.sorted { $0.name < $1.name }) { l in
                language(l.name, note: engine.missing.contains(l) ? "Needs a download" : "", on: engine.choice == l) { engine.choice = l }
            }
        }
        .padding(6)
        .frame(width: 270)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func language(_ name: String, note: String, on: Bool, _ pick: @escaping () -> Void) -> some View {
        Button { pick(); layout.menu = false } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.sotto).opacity(on ? 1 : 0).frame(width: 14)
                Text(name).font(.system(size: 13, weight: on ? .semibold : .regular))
                Spacer(minLength: 8)
                Text(note).font(.system(size: 11)).opacity(0.7)
            }
            .padding(.horizontal, 8).frame(height: 28)
        }
        .buttonStyle(RowStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: settings

    private var settings: some View {
        VStack(alignment: .leading, spacing: 9) {
            stepper("Text size", "\(Int(size))", { size = max(14, size - 2) }, { size = min(44, size + 2) })
            stepper("Background darkness", "\(Int(background))%", { background = max(0, background - 10) }, { background = min(100, background + 10) })
            stepper("Sentences on screen", note: "How many stay visible at once", "\(lines)", { lines = max(1, lines - 1) }, { lines = min(3, lines + 1) })
            HStack(spacing: 4) {
                label("Show original language", "The words as spoken, above the English")
                Spacer(minLength: 8)
                chip("Off", !showOriginal) { showOriginal = false }
                chip("On", showOriginal) { showOriginal = true }
            }
            Text("Control-Option-S shows or hides Sotto from any app.").font(.system(size: 11)).opacity(0.65)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12))
    }

    private func label(_ name: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.system(size: 13))
            if !note.isEmpty { Text(note).font(.system(size: 11)).opacity(0.65) }
        }
        .lineLimit(1)
    }

    private func chip(_ name: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1).fixedSize()
                .foregroundStyle(on ? .black : .white)
                .padding(.horizontal, 9).frame(height: 26)
                .background(on ? Color.sotto : Color(white: 0.2), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func stepper(_ name: String, note: String = "", _ value: String, _ less: @escaping () -> Void, _ more: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            label(name, note)
            Spacer(minLength: 8)
            step("minus", "Less: \(name)", less)
            Text(value).font(.system(size: 13, weight: .medium)).monospacedDigit().frame(width: 40)
            step("plus", "More: \(name)", more)
        }
        .frame(maxWidth: .infinity)
    }

    private func step(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).frame(width: 26, height: 26)
                .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(name)
    }
}

/// A list row that lights up under the pointer.
struct RowStyle: ButtonStyle {
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.white.opacity(configuration.isPressed ? 0.2 : over ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .onHover { over = $0 }
    }
}

/// Moves with the sound, so you can see that Sotto hears the film.
struct Meter: View {
    let engine: Engine
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { t in
            let level = engine.feeder?.level ?? 0
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let sway = 0.6 + 0.4 * sin(t.date.timeIntervalSinceReferenceDate * 9 + Double(i) * 1.7)
                    Capsule().fill(Color.sotto).frame(width: 3, height: 3 + 11 * level * sway)
                }
            }
            .frame(height: 14)
        }
        .accessibilityHidden(true)
    }
}
