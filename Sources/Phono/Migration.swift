import Foundation

/// Phono used to be called Earshot. On first launch, carry over what Earshot left behind:
/// the recordings folder, the speech model and the remembered settings. Each step runs only
/// when the old thing exists and the new one doesn't, so it never overwrites anything.
enum Migration {
    static func run() {
        let fm = FileManager.default
        let music = fm.urls(for: .musicDirectory, in: .userDomainMask)[0]
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        for (old, new) in [(music.appendingPathComponent("Earshot"), music.appendingPathComponent("Phono")),
                           (support.appendingPathComponent("Earshot"), support.appendingPathComponent("Phono"))]
        where fm.fileExists(atPath: old.path) && !fm.fileExists(atPath: new.path) {
            try? fm.moveItem(at: old, to: new)
        }

        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedFromEarshot") else { return }
        if let old = UserDefaults(suiteName: "com.tigrank.earshot") {
            for (oldKey, newKey) in [("recordingName", "recordingName"), ("sourceBundleID", "sourceBundleID"),
                                     ("NSWindow Frame EarshotPanel", "NSWindow Frame PhonoPanel")]
            where defaults.object(forKey: newKey) == nil {
                if let value = old.object(forKey: oldKey) { defaults.set(value, forKey: newKey) }
            }
        }
        defaults.set(true, forKey: "migratedFromEarshot")
    }
}
