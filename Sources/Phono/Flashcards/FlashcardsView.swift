import AVFoundation
import SwiftUI

/// The Flashcards window: every recording, what happened to it, and a button to make cards.
struct FlashcardsView: View {
    @Environment(AppModel.self) private var model
    @State private var maker = CardMaker.shared
    @State private var files: [RecordingFile] = []
    @State private var tokenSaved = ClaudeToken.isSaved
    @State private var tokenField = ""
    @State private var showToken = false

    var body: some View {
        @Bindable var maker = maker
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Phono turns each recording into Anki cards: it cuts the silence, transcribes with Whisper, has Claude choose the words and write each card, cuts an audio clip for every example, and adds the cards to Anki.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 18) {
                    Toggle("Make cards after each recording", isOn: $maker.autoAfterRecording)
                    Stepper("\(maker.cardsPerRecording) cards per recording", value: $maker.cardsPerRecording, in: 5...40, step: 5)
                    Spacer()
                    Button(tokenSaved ? "Claude token: saved" : "Claude token…") { showToken.toggle() }
                        .popover(isPresented: $showToken, arrowEdge: .bottom) { tokenPopover }
                }
            }
            .padding(16)
            Divider()
            if files.isEmpty {
                ContentUnavailableView("No recordings yet", systemImage: "waveform",
                                       description: Text("Recordings in \(displayPath(model.folder)) show up here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(files) { file in
                    RecordingRow(file: file)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
            Divider()
            HStack {
                Button("Open Transcripts Folder") {
                    let url = model.folder.appendingPathComponent("Transcripts")
                    NSWorkspace.shared.open(FileManager.default.fileExists(atPath: url.path) ? url : model.folder)
                }
                Spacer()
                Button("Refresh") { reload() }
            }
            .padding(12)
        }
        .frame(minWidth: 680, minHeight: 420)
        .onAppear(perform: reload)
        .onChange(of: maker.current) { reload() }
    }

    private var tokenPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Claude token").font(.headline)
            Text("Choosing words uses the claude command-line tool with your Claude subscription. Its normal login expires, so for background jobs run this in Terminal and paste the token it prints:")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Text("claude setup-token").font(.callout.monospaced()).textSelection(.enabled)
            SecureField("Paste token", text: $tokenField)
            HStack {
                if tokenSaved {
                    Button("Remove Token") { ClaudeToken.delete(); tokenSaved = false }
                }
                Spacer()
                Button("Save") {
                    ClaudeToken.save(tokenField)
                    tokenField = ""
                    tokenSaved = ClaudeToken.isSaved
                    showToken = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(tokenField.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("Kept in your login keychain.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 360)
    }

    private func reload() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: model.folder, includingPropertiesForKeys: keys)) ?? []
        files = urls.filter { $0.pathExtension.lowercased() == "m4a" }
            .map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                return RecordingFile(url: url, date: values?.contentModificationDate ?? .distantPast,
                                     bytes: values?.fileSize ?? 0)
            }
            .sorted { $0.date > $1.date }
    }
}

struct RecordingFile: Identifiable {
    let url: URL
    let date: Date
    let bytes: Int
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    /// Files Core Audio never sent any audio to are just a 557-byte header.
    var isEmpty: Bool { bytes < 4096 }
}

private struct RecordingRow: View {
    let file: RecordingFile
    @State private var maker = CardMaker.shared

    var body: some View {
        let record = maker.records[file.url.lastPathComponent]
        let isCurrent = maker.current == file.url.lastPathComponent
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).font(.body.weight(.medium)).lineLimit(1)
                statusLine(record, isCurrent: isCurrent)
            }
            Spacer(minLength: 8)
            Picker("", selection: Binding(get: { maker.language(for: file.url) },
                                          set: { maker.setLanguage($0, for: file.url) })) {
                ForEach(StudyLanguage.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 110)
            .disabled(file.isEmpty || maker.isBusy(file.url))
            actionButton(record)
                .frame(width: 112)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func statusLine(_ record: CardMaker.Record?, isCurrent: Bool) -> some View {
        let date = file.date.formatted(date: .abbreviated, time: .shortened)
        if file.isEmpty {
            Text("\(date) · empty: no audio was recorded").font(.caption).foregroundStyle(.secondary)
        } else if isCurrent {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(maker.stage + (maker.progress.map { " \(Int($0 * 100))%" } ?? "")).font(.caption)
            }
        } else if let record {
            Text(record.message.isEmpty ? date : record.message)
                .font(.caption)
                .foregroundStyle(record.status == .failed ? Color.red : .secondary)
                .lineLimit(2)
                .textSelection(.enabled)
        } else {
            Text("\(date) · \(ByteCountFormatter.string(fromByteCount: Int64(file.bytes), countStyle: .file))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func actionButton(_ record: CardMaker.Record?) -> some View {
        switch record?.status {
        case .queued, .working:
            Text(record?.status == .queued ? "Waiting" : "Working").foregroundStyle(.secondary)
        case .done:
            if let deck = record?.deck, (record?.cards ?? 0) > 0 {
                Button("Show in Anki") { Task { await Anki.browse(deck: deck, tag: record?.tag) } }
            } else {
                Button("Make Again") { maker.enqueue(file.url) }
            }
        case .failed:
            Button("Try Again") { maker.enqueue(file.url) }.disabled(file.isEmpty)
        case nil:
            Button("Make Cards") { maker.enqueue(file.url) }.disabled(file.isEmpty)
        }
    }
}

func displayPath(_ url: URL) -> String {
    url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
}

/// A plain window for the flashcards list.
final class FlashcardsWindow: NSWindow {
    @MainActor init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        contentView = NSHostingView(rootView: FlashcardsView().environment(AppModel.shared))
        title = "Phono Flashcards"
        isReleasedWhenClosed = false
        if !setFrameUsingName("PhonoFlashcards") { center() }
        setFrameAutosaveName("PhonoFlashcards")
    }
}
