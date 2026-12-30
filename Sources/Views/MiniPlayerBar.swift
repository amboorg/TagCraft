import SwiftUI

public struct MiniPlayerBar: View {
    @Bindable var store: AppStore
    @State private var showRemainingTime: Bool = false
    @State private var waveformPeaks: [Float]? = nil
    @State private var isTrackHovered: Bool = false
    @State private var draggingProgress: Double? = nil

    public var body: some View {
        let activeTrack = store.activeAuditionTrack

        VStack(spacing: 0) {
            Divider().opacity(0.5)

            HStack(spacing: 14) {
                if let track = activeTrack {
                    let isCurrentLoaded = store.player.currentTrackID == track.id
                    let isTrackPlaying = isCurrentLoaded && store.player.isPlaying
                    let totalDuration = max(0, isCurrentLoaded && store.player.duration > 0 ? store.player.duration : track.properties.duration)
                    let playbackTime = isCurrentLoaded ? store.player.currentTime : 0
                    let displayedTime = draggingProgress.map { $0 * totalDuration } ?? playbackTime
                    let progress = totalDuration > 0 ? min(1, max(0, displayedTime / totalDuration)) : 0

                    // 1. Track Info (fixed compact width, click scrolls & highlights track in table)
                    Button {
                        store.revealTrackInList(track.id)
                    } label: {
                        HStack(spacing: 10) {
                            ArtworkImageView(artwork: track.draft.artwork, size: 36, cornerRadius: 6)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayTitle)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text(track.displayArtist)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isTrackHovered ? TC.surfaceHover : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: 190, alignment: .leading)
                    .onHover { hovering in
                        isTrackHovered = hovering
                    }
                    .help(String(localized: "Jump to track in list", comment: "Tooltip on track info in bottom player bar"))

                    // 2. Transport Controls (Previous, Play/Pause, Next — no -15s/+15s)
                    HStack(spacing: 4) {
                        Button {
                            store.playAdjacentTrack(delta: -1)
                        } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(store.canPlayPrevious ? .secondary : .quaternary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!store.canPlayPrevious)
                        .help(String(localized: "Previous Track", comment: "Tooltip for previous track button"))

                        Button {
                            store.player.togglePlay(track: track)
                        } label: {
                            Image(systemName: isTrackPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .offset(x: isTrackPlaying ? 0 : 1)
                                .frame(width: 32, height: 32)
                                .background(
                                    Circle()
                                        .fill(TC.accent)
                                        .shadow(color: TC.accent.opacity(0.28), radius: 4, y: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(isTrackPlaying ? String(localized: "Pause", comment: "Pause tooltip") : String(localized: "Play", comment: "Play tooltip"))

                        Button {
                            store.playAdjacentTrack(delta: 1)
                        } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(store.canPlayNext ? .secondary : .quaternary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!store.canPlayNext)
                        .help(String(localized: "Next Track", comment: "Tooltip for next track button"))
                    }
                    .fixedSize()

                    // 3. Full-width Interactive Waveform Scrubber
                    HStack(spacing: 8) {
                        Text(formatTime(displayedTime))
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)

                        WaveformScrubberView(
                            peaks: waveformPeaks,
                            progress: progress,
                            duration: totalDuration,
                            accentColor: TC.accent,
                            onScrubChange: { ratio in
                                draggingProgress = ratio
                                let target = ratio * totalDuration
                                if store.player.currentTrackID == track.id {
                                    store.player.seek(to: target)
                                }
                            },
                            onScrubEnd: { ratio in
                                let target = ratio * totalDuration
                                draggingProgress = nil
                                if store.player.currentTrackID == track.id {
                                    store.player.seek(to: target)
                                } else {
                                    store.player.play(track: track, startAt: target)
                                }
                            }
                        )
                        .frame(minWidth: 140, maxWidth: .infinity, minHeight: 34, maxHeight: 34)

                        Button {
                            showRemainingTime.toggle()
                        } label: {
                            Text(formattedRightTime(elapsed: displayedTime, total: totalDuration))
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Toggle remaining / total duration", comment: "Tooltip on duration label in player bar"))
                    }
                    .frame(maxWidth: .infinity)
                    .task(id: track.url) {
                        waveformPeaks = await WaveformService.shared.cachedPeaks(for: track.url)
                        if waveformPeaks == nil {
                            let loaded = await WaveformService.shared.peaks(for: track.url)
                            if !Task.isCancelled {
                                waveformPeaks = loaded
                            }
                        }
                    }

                    // 4. Volume & Track Counter / Toast
                    HStack(spacing: 12) {
                        HStack(spacing: 6) {
                            Button {
                                store.player.toggleMute()
                            } label: {
                                Image(systemName: volumeIconName)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(store.player.isMuted ? .tertiary : .secondary)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(store.player.isMuted ? String(localized: "Unmute", comment: "Unmute button tooltip") : String(localized: "Mute", comment: "Mute button tooltip"))

                            Slider(
                                value: Binding(
                                    get: { Double(store.player.isMuted ? 0 : store.player.volume) },
                                    set: { store.player.volume = Float($0) }
                                ),
                                in: 0...1
                            )
                            .controlSize(.mini)
                            .tint(TC.accent)
                            .frame(width: 84)
                        }
                        .fixedSize()

                        rightStatusView
                    }
                    .fixedSize(horizontal: true, vertical: false)
                } else {
                    Text("Ready — drop tracks into the window", comment: "Status bar idle message when no tracks are loaded")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    Spacer()

                    if let toast = store.toast {
                        toastBadge(toast)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
        .animation(.easeInOut(duration: 0.2), value: store.toast)
    }

    @ViewBuilder
    private var rightStatusView: some View {
        if let toast = store.toast {
            toastBadge(toast)
        } else if !store.tracks.isEmpty {
            HStack(spacing: 6) {
                Text(String(localized: "Tracks: \(store.tracks.count)", comment: "Status bar total tracks count"))
                if store.modifiedCount > 0 {
                    Text("·")
                    Text(String(localized: "Modified: \(store.modifiedCount)", comment: "Status bar modified tracks count"))
                        .foregroundStyle(TC.accent)
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.primary.opacity(0.82))
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(TC.surfaceSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(TC.hairline, lineWidth: 1)
            )
        }
    }

    private func toastBadge(_ toast: ToastMessage) -> some View {
        HStack(spacing: 6) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(toast.isError ? TC.danger : TC.success)
            Text(toast.text)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: 340, alignment: .trailing)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill((toast.isError ? TC.danger : TC.success).opacity(0.12))
        )
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var volumeIconName: String {
        if store.player.isMuted || store.player.volume <= 0.001 {
            return "speaker.slash.fill"
        } else if store.player.volume < 0.33 {
            return "speaker.wave.1.fill"
        } else if store.player.volume < 0.66 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }

    private func formattedRightTime(elapsed: TimeInterval, total: TimeInterval) -> String {
        if showRemainingTime {
            let remaining = max(0, total - elapsed)
            return "-\(formatTime(remaining))"
        }
        return formatTime(total)
    }

    private func formatTime(_ secs: TimeInterval) -> String {
        guard secs.isFinite && secs > 0 else { return "0:00" }
        let total = Int(secs)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct WaveformScrubberView: View {
    let peaks: [Float]?
    let progress: Double
    let duration: TimeInterval
    let accentColor: Color
    let onScrubChange: (Double) -> Void
    let onScrubEnd: (Double) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoverRatio: Double? = nil
    @State private var hoverX: CGFloat = 0
    @State private var isDragging: Bool = false

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height = max(1, geo.size.height)

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    drawWaveform(in: &context, size: size)
                }
                .frame(width: width, height: height)

                // Hover time indicator pill
                if let ratio = hoverRatio, duration > 0 {
                    let timeStr = formatTime(ratio * duration)
                    let clampedX = min(max(24, hoverX), width - 24)
                    Text(timeStr)
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(colorScheme == .dark ? Color.white : Color.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(colorScheme == .dark ? Color(nsColor: .windowBackgroundColor).opacity(0.92) : Color(nsColor: .controlBackgroundColor).opacity(0.96))
                                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 4, y: 1)
                        )
                        .overlay(
                            Capsule()
                                .stroke(TC.hairline, lineWidth: 0.75)
                        )
                        .position(x: clampedX, y: -6)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let x = min(max(0, location.x), width)
                    hoverX = x
                    hoverRatio = Double(x / width)
                case .ended:
                    if !isDragging {
                        hoverRatio = nil
                    }
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        let x = min(max(0, value.location.x), width)
                        let ratio = Double(x / width)
                        hoverX = x
                        hoverRatio = ratio
                        onScrubChange(ratio)
                    }
                    .onEnded { value in
                        isDragging = false
                        let x = min(max(0, value.location.x), width)
                        let ratio = Double(x / width)
                        onScrubEnd(ratio)
                    }
            )
        }
    }

    private func drawWaveform(in context: inout GraphicsContext, size: CGSize) {
        let width = size.width
        let height = size.height
        guard width > 4, height > 4 else { return }

        // High-density fine vertical bars (~160–260 on wide windows, adaptive when narrow)
        let idealStep: CGFloat = 2.35
        let rawCount = Int(width / idealStep)
        let barCount = max(72, min(260, rawCount))
        let step = width / CGFloat(barCount)
        let barWidth = max(1.1, min(1.5, step * 0.56))
        let midY = height * 0.5
        let maxBarHeight = height - 8

        let playedX = CGFloat(min(1, max(0, progress))) * width
        let unplayedColor = colorScheme == .dark
            ? Color.white.opacity(0.20)
            : Color.black.opacity(0.17)
        let hoverHighlightColor = colorScheme == .dark
            ? Color.white.opacity(0.36)
            : Color.black.opacity(0.30)
        let playedColor = accentColor

        let resampled = resample(peaks: peaks, to: barCount)
        let hoverPosX = hoverRatio.map { CGFloat($0) * width }

        for i in 0..<barCount {
            let xCenter = (CGFloat(i) + 0.5) * step
            let amp = CGFloat(resampled[i])
            let barH = max(2.5, amp * maxBarHeight)
            let rect = CGRect(
                x: xCenter - barWidth * 0.5,
                y: midY - barH * 0.5,
                width: barWidth,
                height: barH
            )
            let barPath = Path(roundedRect: rect, cornerRadius: barWidth * 0.5)

            let color: Color
            if xCenter <= playedX {
                color = playedColor
            } else if let hx = hoverPosX, xCenter <= hx {
                color = hoverHighlightColor
            } else {
                color = unplayedColor
            }
            context.fill(barPath, with: .color(color))
        }

        // Subtle vertical hover guide line
        if let hx = hoverPosX {
            let guideRect = CGRect(x: hx - 0.5, y: 3, width: 1, height: height - 6)
            context.fill(
                Path(guideRect),
                with: .color((colorScheme == .dark ? Color.white : Color.black).opacity(0.24))
            )
        }

        // Crisp vertical playhead with top & bottom end-caps (matching Audition Bar design)
        let headX = min(max(3, playedX), width - 3)
        let playheadColor = accentColor
        let lineRect = CGRect(x: headX - 0.75, y: 2.5, width: 1.5, height: height - 5)
        context.fill(Path(lineRect), with: .color(playheadColor))

        let capW: CGFloat = 5.0
        let capH: CGFloat = 2.6
        let topCap = CGRect(x: headX - capW * 0.5, y: 1.0, width: capW, height: capH)
        let botCap = CGRect(x: headX - capW * 0.5, y: height - 1.0 - capH, width: capW, height: capH)
        context.fill(Path(roundedRect: topCap, cornerRadius: capH * 0.5), with: .color(playheadColor))
        context.fill(Path(roundedRect: botCap, cornerRadius: capH * 0.5), with: .color(playheadColor))
    }

    private func resample(peaks: [Float]?, to count: Int) -> [Float] {
        guard let peaks, !peaks.isEmpty else {
            // Subtle flat placeholder while peaks decode asynchronously
            return [Float](repeating: 0.14, count: count)
        }
        if peaks.count == count { return peaks }

        var result = [Float](repeating: 0.14, count: count)
        let scale = Double(peaks.count) / Double(count)
        for i in 0..<count {
            let start = Int(Double(i) * scale)
            let end = max(start + 1, min(peaks.count, Int(Double(i + 1) * scale)))
            var peak: Float = 0
            for j in start..<end {
                if peaks[j] > peak { peak = peaks[j] }
            }
            result[i] = peak
        }
        return result
    }

    private func formatTime(_ secs: TimeInterval) -> String {
        guard secs.isFinite && secs > 0 else { return "0:00" }
        let total = Int(secs)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
