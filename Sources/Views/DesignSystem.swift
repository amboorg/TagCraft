import SwiftUI

public enum TC {
    // Crisp macOS System Blue & Semantic Palette
    public static let accent = Color(red: 0.04, green: 0.52, blue: 1.0)
    public static let accentSoft = Color(red: 0.04, green: 0.52, blue: 1.0).opacity(0.15)
    public static let success = Color(red: 0.16, green: 0.76, blue: 0.49)
    public static let successSoft = Color(red: 0.16, green: 0.76, blue: 0.49).opacity(0.14)
    public static let warning = Color(red: 0.95, green: 0.65, blue: 0.18)
    public static let warningSoft = Color(red: 0.95, green: 0.65, blue: 0.18).opacity(0.15)
    public static let danger = Color(red: 0.92, green: 0.34, blue: 0.36)

    // Refined Adaptive Surfaces (macOS Native Light & Dark)
    public static let hairline = Color.primary.opacity(0.10)
    public static let surfaceSubtle = Color.primary.opacity(0.045)
    public static let surfaceHover = Color.primary.opacity(0.065)
    public static let surfaceSelected = Color(red: 0.04, green: 0.52, blue: 1.0).opacity(0.16)
}

public struct ArtworkImageView: View {
    public let artwork: ArtworkData?
    public let size: CGFloat
    public let cornerRadius: CGFloat
    public let onDarkSelection: Bool

    @Environment(\.colorScheme) private var colorScheme

    public init(
        artwork: ArtworkData?,
        size: CGFloat,
        cornerRadius: CGFloat = 8,
        onDarkSelection: Bool = false
    ) {
        self.artwork = artwork
        self.size = size
        self.cornerRadius = cornerRadius
        self.onDarkSelection = onDarkSelection
    }

    public var body: some View {
        ZStack {
            if let artwork, let nsImage = NSImage(data: artwork.data) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                ZStack {
                    Rectangle()
                        .fill(
                            onDarkSelection
                                ? Color.white.opacity(0.18)
                                : (colorScheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.075))
                        )
                    Image(systemName: "music.note")
                        .font(.system(size: max(12, size * 0.34), weight: .medium))
                        .foregroundStyle(
                            onDarkSelection
                                ? Color.white.opacity(0.82)
                                : (colorScheme == .dark ? Color.white.opacity(0.38) : Color.black.opacity(0.36))
                        )
                }
                .frame(width: size, height: size)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(
                    onDarkSelection ? Color.white.opacity(0.22) : Color.primary.opacity(0.09),
                    lineWidth: 0.5
                )
        )
    }
}

public struct PillButtonStyle: ButtonStyle {
    public let tint: Color
    public let prominent: Bool

    @Environment(\.colorScheme) private var colorScheme

    public init(tint: Color = TC.accent, prominent: Bool = false) {
        self.tint = tint
        self.prominent = prominent
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(prominent ? .white : .primary)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        prominent
                            ? tint
                            : (colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.045))
                    )
                    .opacity(configuration.isPressed ? 0.82 : 1.0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(
                        prominent
                            ? tint.opacity(0.35)
                            : (colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)),
                        lineWidth: 0.8
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
