import AppKit
import Observation
import SwiftUI

public struct AccentPreset: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let hex: String

    public init(name: String, hex: String) {
        self.id = hex
        self.name = name
        self.hex = hex
    }
}

@MainActor
@Observable
public final class TCTheme {
    public static let shared = TCTheme()

    public static let defaultHex = "#0A84FF"
    private static let storageKey = "tagcraft.ui.accentHex"

    public static let presets: [AccentPreset] = [
        AccentPreset(name: "Blue", hex: "#0A84FF"),
        AccentPreset(name: "Indigo", hex: "#5E5CE6"),
        AccentPreset(name: "Purple", hex: "#AF52DE"),
        AccentPreset(name: "Pink", hex: "#FF375F"),
        AccentPreset(name: "Orange", hex: "#FF9F0A"),
        AccentPreset(name: "Green", hex: "#30D158"),
        AccentPreset(name: "Teal", hex: "#32ADE6")
    ]

    public var accentHex: String {
        didSet {
            UserDefaults.standard.set(accentHex, forKey: Self.storageKey)
        }
    }

    public var accentColor: Color {
        Self.color(fromHex: accentHex) ?? Color(red: 0.04, green: 0.52, blue: 1.0)
    }

    private init() {
        if let saved = UserDefaults.standard.string(forKey: Self.storageKey),
           Self.color(fromHex: saved) != nil {
            self.accentHex = saved
        } else {
            self.accentHex = Self.defaultHex
        }
    }

    public func setAccent(color: Color) {
        if let hex = Self.hex(from: color) {
            accentHex = hex
        }
    }

    public func resetAccent() {
        accentHex = Self.defaultHex
    }

    public static func color(fromHex hex: String) -> Color? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else { return nil }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    public static func hex(from color: Color) -> String? {
        let nsColor = NSColor(color)
        guard let rgb = nsColor.usingColorSpace(.sRGB) else { return nil }
        let r = Int((max(0, min(1, rgb.redComponent)) * 255).rounded())
        let g = Int((max(0, min(1, rgb.greenComponent)) * 255).rounded())
        let b = Int((max(0, min(1, rgb.blueComponent)) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

public enum TC {
    // Dynamic User-Customizable Accent & Semantic Palette
    @MainActor public static var accent: Color { TCTheme.shared.accentColor }
    @MainActor public static var accentSoft: Color { TCTheme.shared.accentColor.opacity(0.15) }
    public static let success = Color(red: 0.16, green: 0.76, blue: 0.49)
    public static let successSoft = Color(red: 0.16, green: 0.76, blue: 0.49).opacity(0.14)
    public static let warning = Color(red: 0.95, green: 0.65, blue: 0.18)
    public static let warningSoft = Color(red: 0.95, green: 0.65, blue: 0.18).opacity(0.15)
    public static let danger = Color(red: 0.92, green: 0.34, blue: 0.36)

    // Refined Adaptive Surfaces (macOS Native Light & Dark)
    public static let hairline = Color.primary.opacity(0.10)
    public static let surfaceSubtle = Color.primary.opacity(0.045)
    public static let surfaceHover = Color.primary.opacity(0.065)
    @MainActor public static var surfaceSelected: Color { TCTheme.shared.accentColor.opacity(0.16) }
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
    public let tint: Color?
    public let prominent: Bool

    @Environment(\.colorScheme) private var colorScheme

    public init(tint: Color? = nil, prominent: Bool = false) {
        self.tint = tint
        self.prominent = prominent
    }

    public func makeBody(configuration: Configuration) -> some View {
        let resolvedTint = tint ?? TC.accent
        return configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(prominent ? .white : .primary)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        prominent
                            ? resolvedTint
                            : (colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.045))
                    )
                    .opacity(configuration.isPressed ? 0.82 : 1.0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(
                        prominent
                            ? resolvedTint.opacity(0.35)
                            : (colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)),
                        lineWidth: 0.8
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
