import SwiftUI

public struct EmptyDropZoneView: View {
    @Bindable var store: AppStore
    let isTargeted: Bool

    private let formats = ["MP3", "FLAC", "M4A", "ALAC", "WAV", "AIFF", "OGG", "OPUS"]

    public var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 24) {
                // TagCraft logo emblem
                ZStack {
                    Image("TagCraftLogo")
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 82, height: 82)
                        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                        .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 19, style: .continuous)
                                .stroke(isTargeted ? TC.accent : Color.white.opacity(0.14), lineWidth: isTargeted ? 2 : 0.8)
                        )
                        .scaleEffect(isTargeted ? 1.06 : 1.0)
                        .animation(.spring(response: 0.25, dampingFraction: 0.78), value: isTargeted)
                }

                VStack(spacing: 8) {
                    Text(
                        isTargeted
                            ? String(localized: "Drop to load tracks", comment: "Drop zone headline when files are dragged over")
                            : String(localized: "Drop tracks or folders here", comment: "Empty state headline prompting user to drop audio files")
                    )
                        .font(.system(size: 21, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)

                    Text("Drop 100+ files at once — TagCraft quickly finds accurate tags & HD cover art", comment: "Empty state subtitle describing batch tagging")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                }

                HStack(spacing: 10) {
                    Button {
                        store.presentOpenPanel(foldersOnly: false)
                    } label: {
                        Label(String(localized: "Add Files", comment: "Primary button to choose audio files"), systemImage: "plus.circle.fill")
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                    .disabled(store.isFileOperationInProgress)

                    Button {
                        store.presentOpenPanel(foldersOnly: true)
                    } label: {
                        Label(String(localized: "Open Folder", comment: "Secondary button to choose a folder of audio files"), systemImage: "folder")
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .disabled(store.isFileOperationInProgress)
                }

                // Supported format badges
                HStack(spacing: 6) {
                    ForEach(formats, id: \.self) { fmt in
                        Text(fmt)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(TC.surfaceSubtle)
                            )
                            .overlay(
                                Capsule()
                                    .stroke(TC.hairline, lineWidth: 0.7)
                            )
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 44)
            .padding(.vertical, 48)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isTargeted ? TC.accentSoft.opacity(0.45) : TC.surfaceSubtle.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        isTargeted ? TC.accent : TC.hairline,
                        style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: [7, 6])
                    )
            )
            .scaleEffect(isTargeted ? 1.015 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isTargeted)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}
