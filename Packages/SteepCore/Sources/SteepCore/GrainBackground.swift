import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

public struct GrainBackground: View {
    private let themeStore: ThemeStore

    @State private var grainImage: PlatformImage?

    private var theme: Theme { themeStore.current }
    private var previous: Theme { themeStore.previous }
    private var progress: Double { themeStore.transitionProgress }

    public init(themeStore: ThemeStore) {
        self.themeStore = themeStore
    }

    public var body: some View {
        ZStack {
            Color(platformColor: themeStore.displayedBackgroundColor)
                .ignoresSafeArea()

            // Cross-fade gradient overlays (light themes have a vignette, dark
            // ones have none). The outgoing theme's layers exist only mid-fade.
            ZStack {
                if progress < 1 {
                    previous.gradientOverlay
                        .opacity(1 - progress)
                }
                theme.gradientOverlay
                    .opacity(progress)
            }
            .ignoresSafeArea()

            if let grain = grainImage {
                // Cross-fade the grain blend mode by stacking two passes.
                ZStack {
                    if progress < 1 {
                        grainLayer(grain, for: previous, opacity: 1 - progress)
                    }
                    grainLayer(grain, for: theme, opacity: progress)
                }
                .ignoresSafeArea()
            }
        }
        .task { grainImage = await Self.grain.value }
    }

    private func grainLayer(_ grain: PlatformImage, for theme: Theme, opacity: Double) -> some View {
        Image(platformImage: grain)
            .resizable(resizingMode: .tile)
            .opacity(0.055 * opacity)
            .blendMode(theme.grainIsLight ? .screen : .multiply)
    }

    /// The same noise for every theme and window, so it is made once.
    private static let grain = Task.detached(priority: .userInitiated) { () -> PlatformImage? in
        let size = CGSize(width: 512, height: 512)
        guard let output = CIFilter(name: "CIRandomGenerator")?.outputImage else { return nil }
        let cropped = output.cropped(to: CGRect(origin: .zero, size: size))
        guard let cgImage = CIContext().createCGImage(cropped, from: cropped.extent) else { return nil }
        return makePlatformImage(cgImage, size: size)
    }
}
