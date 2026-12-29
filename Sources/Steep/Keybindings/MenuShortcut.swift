// Sources/Steep/Keybindings/MenuShortcut.swift
import AppKit

/// Finds the menu item that already answers a key press.
@MainActor
enum MenuShortcut {
    static func title(matching event: NSEvent, in menu: NSMenu?) -> String? {
        guard let menu, let key = event.charactersIgnoringModifiers, !key.isEmpty else { return nil }
        for item in menu.items {
            if let title = title(matching: event, in: item.submenu) { return title }
            if matches(item, key: key, modifiers: event.modifierFlags) { return item.title }
        }
        return nil
    }

    private static func matches(_ item: NSMenuItem, key: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        // Globe-key items, such as the system's window tiling, need a key the
        // recorder never stores.
        guard item.keyEquivalent.lowercased() == key.lowercased(),
              !item.keyEquivalentModifierMask.contains(.function) else { return false }
        let chord: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let pressed = modifiers.intersection(chord)
        let wanted = item.keyEquivalentModifierMask.intersection(chord)
        // Shift is already part of a symbol such as "+", which items list bare.
        let isLetter = key.first?.isLetter == true
        return pressed == wanted || (!isLetter && pressed.subtracting(.shift) == wanted)
    }
}
