import AppKit
import SwiftUI
import UniformTypeIdentifiers

func clockText(_ s: Double) -> String {
    let n = Int(s)
    return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
}

/// The usual subtitle file format, which video players can open.
func srt(_ lines: [Said]) -> String {
    func t(_ s: Double) -> String {
        let ms = Int((max(0, s) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
    return lines.enumerated().map { i, l in
        let end = i + 1 < lines.count ? min(l.end, max(l.start + 0.5, lines[i + 1].start)) : l.end
        return "\(i + 1)\n\(t(l.start)) --> \(t(end))\n\(l.english)\n"
    }.joined(separator: "\n")
}

struct TranscriptView: View {
    @ObservedObject var engine: Engine
    @State private var search = ""

    private var shown: [Said] {
        search.isEmpty ? engine.history : engine.history.filter {
            $0.english.localizedCaseInsensitiveContains(search) || $0.original.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Search", text: $search).textFieldStyle(.roundedBorder)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(shown.map(\.english).joined(separator: "\n"), forType: .string)
                }
                Button("Save…") { save() }
                Button("Clear") { engine.history = [] }
            }
            .disabled(engine.history.isEmpty)
            .padding(12)
            Divider()
            if shown.isEmpty {
                Text(engine.history.isEmpty ? "Finished sentences appear here while you watch." : "No sentence has “\(search)”.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(shown) { l in
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                Text(clockText(l.start)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                                    .frame(width: 52, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(l.english).font(.system(size: 15))
                                    if l.lang != .en { Text(l.original).font(.system(size: 13)).foregroundStyle(.secondary) }
                                }
                                .textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(16)
                }
                .defaultScrollAnchor(.bottom)
            }
        }
        .frame(minWidth: 420, minHeight: 300)
    }

    private func save() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Subtitles.srt"
        p.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
        if p.runModal() == .OK, let url = p.url {
            do { try srt(engine.history).write(to: url, atomically: true, encoding: .utf8) }
            catch { NSAlert(error: error).runModal() }
        }
    }
}
