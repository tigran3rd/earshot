import AppKit
import Observation

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let recorder = SystemAudioRecorder()

    var source: CaptureSource = .allApps {
        didSet {
            if case .app(let a) = source { UserDefaults.standard.set(a.bundleID, forKey: "sourceBundleID") }
            else { UserDefaults.standard.removeObject(forKey: "sourceBundleID") }
        }
    }
    /// Name for the recording's file. It can be edited while recording: the file is
    /// renamed to whatever this says when you press Stop.
    var recordingName: String {
        didSet { UserDefaults.standard.set(recordingName, forKey: "recordingName") }
    }
    private(set) var lastRecording: URL?

    /// Recordings are saved here as .m4a files.
    let folder: URL = {
        let url = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Phono", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private var currentURL: URL?
    /// The file name (without number suffix) the current recording was started under.
    private var startedBaseName: String?

    private init() {
        recordingName = UserDefaults.standard.string(forKey: "recordingName") ?? "My Recording"
        if let id = UserDefaults.standard.string(forKey: "sourceBundleID"), let app = AudioProcesses.app(bundleID: id) {
            source = .app(app)
        }
        // Ask for the System Audio Recording permission up front, so the first recording works.
        if AudioCapturePermission.status() != .granted {
            Task { _ = await AudioCapturePermission.request() }
        }
    }

    func toggleRecording() {
        recorder.isRecording ? stopRecording() : startRecording()
    }

    func togglePause() {
        recorder.setPaused(!recorder.isPaused)
    }

    func startRecording() {
        switch AudioCapturePermission.status() {
        case .granted: break
        case .denied:
            return alert("Phono isn't allowed to record app audio",
                         "Turn on Phono under System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only.",
                         openSettings: true)
        case .unknown:
            Task {
                if await AudioCapturePermission.request() {
                    startRecording()
                } else {
                    alert("Phono needs permission to record app audio",
                          "Allow Phono under System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only, then press Record again.",
                          openSettings: true)
                }
            }
            return
        }
        let url = nextFileURL(for: recordingName)
        do {
            try recorder.start(source: source, to: url)
            currentURL = url
            startedBaseName = baseName(recordingName)
        } catch {
            alert("Couldn't start recording", error.localizedDescription)
        }
    }

    func stopRecording() {
        guard var url = currentURL else { return }
        let heard = recorder.heardSound
        let seconds = recorder.stop()
        currentURL = nil
        // Core Audio sometimes never delivers a single buffer (the file is then just a header).
        // Don't leave an empty file behind.
        if seconds == 0 && recorder.writeError == nil {
            try? FileManager.default.removeItem(at: url)
            startedBaseName = nil
            alert("Nothing was recorded",
                  "No audio arrived from \(source.label), so no file was saved. If the show was playing, choose All Apps as the source and record again.")
            return
        }
        // The name may have been edited while recording: the file takes the name shown at Stop.
        if baseName(recordingName) != startedBaseName {
            let renamed = nextFileURL(for: recordingName)
            do {
                try FileManager.default.moveItem(at: url, to: renamed)
                url = renamed
            } catch {
                alert("Couldn't rename the recording",
                      "It's saved as \(url.lastPathComponent). \(error.localizedDescription)")
            }
        }
        startedBaseName = nil
        lastRecording = url
        if let error = recorder.writeError {
            alert("Part of the recording couldn't be saved",
                  "\(url.lastPathComponent) may be incomplete. \(error.localizedDescription)")
        } else if heard, CardMaker.shared.autoAfterRecording {
            CardMaker.shared.enqueue(url)
        }
        if recorder.writeError == nil, !heard {
            alert("That recording is silent",
                  "Nothing played from \(source.label) while recording. If something did play, check that Phono is allowed under System Audio Recording Only.",
                  openSettings: true)
        }
    }

    func revealLastRecording() {
        if let lastRecording, FileManager.default.fileExists(atPath: lastRecording.path) {
            NSWorkspace.shared.activateFileViewerSelecting([lastRecording])
        } else {
            NSWorkspace.shared.open(folder)
        }
    }

    /// The name as a safe file name: no slashes or colons, never empty.
    private func baseName(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Recording" : cleaned
    }

    /// "My Recording.m4a", then "My Recording 2.m4a", and so on. Never an existing file.
    private func nextFileURL(for name: String) -> URL {
        let base = baseName(name)
        var url = folder.appendingPathComponent(base + ".m4a")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).m4a")
            n += 1
        }
        return url
    }

    private func alert(_ title: String, _ message: String, openSettings: Bool = false) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: "OK")
        if openSettings { a.addButton(withTitle: "Open Settings") }
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertSecondButtonReturn { AudioCapturePermission.openSettings() }
    }
}
