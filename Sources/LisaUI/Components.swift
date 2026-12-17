import ImageIO
import SwiftUI

/// The width of the conversation and of the field below it.
let columnWidth: CGFloat = 740

extension Color {
    /// Behind the conversation.
    static var window: Color {
#if os(macOS)
        Color(nsColor: .windowBackgroundColor)
#else
        Color(uiColor: .systemBackground)
#endif
    }
    /// The color of text, as a fill.
    static var label: Color {
#if os(macOS)
        Color(nsColor: .labelColor)
#else
        Color(uiColor: .label)
#endif
    }
}

/// Where the model runs, for the sentences that say what stays there.
@MainActor var thisDevice: String {
#if os(macOS)
    "this Mac"
#else
    "this \(UIDevice.current.model)"
#endif
}

/// Whether a pointer may hover, so that what shows on hover can wait for it. Touch has no hover.
#if os(macOS)
let hovers = true
#else
let hovers = false
#endif

/// A phone is read at arm's length: the Mac's 14 pt text is 17 pt there, as is iOS's own body text, and every fixed size grows alike.
#if os(macOS)
let textScale: CGFloat = 1
#else
let textScale: CGFloat = 17.0 / 14
#endif
/// The side of the round buttons beside the message field.
let controlSide: CGFloat = hovers ? 30 : 36

extension Font {
    /// A size given for the Mac, scaled for this device.
    static func ui(_ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * textScale, weight: weight, design: design)
    }
}

extension Shape where Self == RoundedRectangle {
    static func rounded(_ radius: CGFloat) -> Self { RoundedRectangle(cornerRadius: radius, style: .continuous) }
}

extension View {
    /// The quiet surface of code, tables and cards.
    func panel() -> some View {
        background(.primary.opacity(0.045), in: .rounded(12)).clipShape(.rounded(12))
            .overlay(RoundedRectangle.rounded(12).strokeBorder(.primary.opacity(0.08)))
    }
}

/// Lights up under the pointer.
struct HoverStyle: ButtonStyle {
    var selected = false
    var radius: CGFloat = 8
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(selected || configuration.isPressed ? 0.1 : hovered ? 0.06 : 0), in: .rounded(radius))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct IconButton: View {
    let icon, help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).contentTransition(.symbolEffect(.replace))
                .font(.ui(12)).foregroundStyle(.secondary).frame(width: 26, height: 26)
        }
        .buttonStyle(HoverStyle(radius: 6)).help(help).accessibilityLabel(help)
    }
}

/// Copies its text, and shows for a moment that it did.
struct CopyButton: View {
    let text: String
    var help = "Copy"
    @State private var copied = false
    var body: some View {
        IconButton(icon: copied ? "checkmark" : "square.on.square", help: copied ? "Copied" : help) {
#if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
#else
            UIPasteboard.general.string = text
#endif
            copied = true
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

/// An image file that fills a frame, decoded at its size on screen.
struct Thumbnail: View {
    let file: URL?
    let width, height: CGFloat
    init(file: URL?, width: CGFloat, height: CGFloat) { self.file = file; self.width = width; self.height = height }
    init(file: URL?, side: CGFloat) { self.init(file: file, width: side, height: side) }
    @State private var image: CGImage?
    var body: some View {
        Color.primary.opacity(0.08)
            .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
            .frame(width: width, height: height).clipShape(.rounded(12)).contentShape(.rect)
            .task(id: file) { if let file { image = await Self.decode(file, side: min(width, height) * 4) } }
    }
    /// Twice the pixels of a Retina frame, for the shorter side of a long image.
    @concurrent private static func decode(_ file: URL, side: CGFloat) async -> CGImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary
        return CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
    }
}

/// A tag beside a name: filled, or outlined for a feature.
struct ModelTag: View {
    let text: String
    var outlined = false
    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium)).lineLimit(1).fixedSize().foregroundStyle(.secondary)
            // Digits and capitals sit above the middle of their line: this centers them in the frame.
            .padding(.horizontal, 5).padding(.top, 1.5).padding(.bottom, 0.5)
            .background(.primary.opacity(outlined ? 0 : 0.08), in: .rounded(4))
            .overlay(RoundedRectangle.rounded(4).strokeBorder(.tertiary).opacity(outlined ? 1 : 0))
            // Next to a name on the same baseline, 1 pt up centers the small capitals on the large ones.
            .alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] + 1 }
    }
}
