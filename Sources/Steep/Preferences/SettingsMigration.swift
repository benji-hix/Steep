// Sources/Steep/Preferences/SettingsMigration.swift
import Foundation

/// The app was called Whitespace until December 2026, under another bundle id
/// and key prefix. The first launch as Steep copies those settings across.
enum SettingsMigration {
    static let oldDomain = "com.benji.Whitespace"
    static let doneKey = "steep.migratedFromWhitespace"
    private static let oldPrefix = "whitespace."
    private static let newPrefix = "steep."

    /// Runs before any store reads its settings. The old domain is only read,
    /// so it stays as a backup. The marker matters: Reset to Defaults deletes
    /// keys, and copying again would bring the old values back.
    static func runIfNeeded(from oldDomain: String = oldDomain, to defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: doneKey) else { return }
        for (key, value) in defaults.persistentDomain(forName: oldDomain) ?? [:] where key.hasPrefix(oldPrefix) {
            let newKey = newPrefix + key.dropFirst(oldPrefix.count)
            if defaults.object(forKey: newKey) == nil {
                defaults.set(value, forKey: newKey)
            }
        }
        defaults.set(true, forKey: doneKey)
    }
}
