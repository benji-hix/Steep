import SwiftUI

// AppKit and UIKit name the same colour, font and image classes differently.
// These are the only places the shared code has to know which one it is on.

#if canImport(UIKit)
import UIKit

public typealias PlatformColor = UIColor
public typealias PlatformFont = UIFont
typealias PlatformImage = UIImage

extension UIColor {
    convenience init(srgbRed red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(red: red, green: green, blue: blue, alpha: alpha)
    }

    var srgbComponents: (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return (red, green, blue, alpha)
    }
}

extension UIFont {
    var hasBoldTrait: Bool { fontDescriptor.symbolicTraits.contains(.traitBold) }
    var hasItalicTrait: Bool { fontDescriptor.symbolicTraits.contains(.traitItalic) }
}

extension Color {
    init(platformColor: UIColor) { self.init(uiColor: platformColor) }
}

extension Image {
    init(platformImage: UIImage) { self.init(uiImage: platformImage) }
}

func makePlatformImage(_ image: CGImage, size: CGSize) -> UIImage {
    UIImage(cgImage: image, scale: CGFloat(image.width) / size.width, orientation: .up)
}
#else
import AppKit

public typealias PlatformColor = NSColor
public typealias PlatformFont = NSFont
typealias PlatformImage = NSImage

extension NSColor {
    var srgbComponents: (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        let color = usingColorSpace(.sRGB) ?? self
        return (color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent)
    }
}

extension NSFont {
    var hasBoldTrait: Bool { fontDescriptor.symbolicTraits.contains(.bold) }
    var hasItalicTrait: Bool { fontDescriptor.symbolicTraits.contains(.italic) }
}

extension Color {
    init(platformColor: NSColor) { self.init(nsColor: platformColor) }
}

extension Image {
    init(platformImage: NSImage) { self.init(nsImage: platformImage) }
}

func makePlatformImage(_ image: CGImage, size: CGSize) -> NSImage {
    NSImage(cgImage: image, size: size)
}
#endif
