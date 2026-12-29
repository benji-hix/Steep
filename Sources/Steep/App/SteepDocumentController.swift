// Sources/Steep/App/SteepDocumentController.swift
import AppKit
import SteepCore
import UniformTypeIdentifiers

/// Types new untitled documents from Settings ▸ Documents ▸ New Files. Without
/// this, AppKit takes the first Editor type in Info.plist, which is Plain Text.
final class SteepDocumentController: NSDocumentController {
    override var defaultType: String? {
        let app = NSApp.delegate as? AppDelegate
        return Self.typeIdentifier(for: app?.preferencesStore.newDocumentType ?? .markdown)
    }

    static func typeIdentifier(for type: NewDocumentType) -> String {
        switch type {
        case .markdown:  SteepDocument.markdownType.identifier
        case .plainText: UTType.plainText.identifier
        }
    }
}
