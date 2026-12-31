import React, { useCallback, useEffect, useRef, useState } from "react";
import { Music2, Pause, Play, SkipBack, SkipForward, Volume1, Volume2, VolumeX } from "lucide-react";
import { tr } from "../i18n/i18n";
import { formatDuration } from "../types";
import {
  getCachedWaveform,
  loadWaveformPeaks,
  resamplePeaks,
  waveformCacheKey,
} from "../waveform";

export interface PlayerBarTrack {
  id: string;
  path: string;
  title: string;
  artist: string;
  duration: number;
  fileSizeBytes: number;
  artworkDataUrl: string | null;
}

interface WaveformPlayerBarProps {
  track: PlayerBarTrack | null;
  isCurrentLoaded: boolean;
  isPlaying: boolean;
  audioRef: React.RefObject<HTMLAudioElement | null>;
  duration: number;
  volume: number;
  isMuted: boolean;
  canPrevious: boolean;
  canNext: boolean;
  trackCount: number;
  modifiedCount: number;
  toast: { text: string; isError?: boolean } | null;
  accentColor?: string;
  onTogglePlay: () => void;
  onPrevious: () => void;
  onNext: () => void;
  onSeek: (seconds: number) => void;
  onVolumeChange: (volume: number) => void;
  onToggleMute: () => void;
  onRevealTrack: (trackId: string) => void;
}

export const WaveformPlayerBar: React.FC<WaveformPlayerBarProps> = ({
  track,
  isCurrentLoaded,
  isPlaying,
  audioRef,
  duration,
  volume,
  isMuted,
  canPrevious,
  canNext,
  trackCount,
  modifiedCount,
  toast,
  accentColor,
  onTogglePlay,
  onPrevious,
  onNext,
  onSeek,
  onVolumeChange,
  onToggleMute,
  onRevealTrack,
}) => {
  const [showRemaining, setShowRemaining] = useState(false);
  const [peaks, setPeaks] = useState<Float32Array | null>(null);
  const [hoverRatio, setHoverRatio] = useState<number | null>(null);
  const [hoverX, setHoverX] = useState(0);
  const [dragRatio, setDragRatio] = useState<number | null>(null);
  const [canvasWidth, setCanvasWidth] = useState(320);

  const canvasBoxRef = useRef<HTMLDivElement | null>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const isDraggingRef = useRef(false);

  const totalDuration = track
    ? Math.max(0, isCurrentLoaded && duration > 0 ? duration : track.duration)
    : 0;
  // The position changes 60 times a second, so it lives here and not in the root component
  const [currentTime, setCurrentTime] = useState(0);
  useEffect(() => {
    const el = audioRef.current;
    if (!el) return;
    const update = () => setCurrentTime(el.currentTime);
    const events = ["timeupdate", "seeked", "loadedmetadata", "emptied", "ended"];
    events.forEach((name) => el.addEventListener(name, update));
    return () => events.forEach((name) => el.removeEventListener(name, update));
  }, [audioRef]);
  useEffect(() => {
    if (!isPlaying) return;
    let frame = 0;
    const tick = () => {
      if (audioRef.current) setCurrentTime(audioRef.current.currentTime);
      frame = window.requestAnimationFrame(tick);
    };
    frame = window.requestAnimationFrame(tick);
    return () => window.cancelAnimationFrame(frame);
  }, [isPlaying, audioRef]);

  const playbackTime = isCurrentLoaded ? currentTime : 0;
  const displayedTime = dragRatio !== null ? dragRatio * totalDuration : playbackTime;
  const progress = totalDuration > 0 ? Math.min(1, Math.max(0, displayedTime / totalDuration)) : 0;

  // Load waveform peaks asynchronously whenever the active track changes
  useEffect(() => {
    if (!track) {
      setPeaks(null);
      return;
    }
    const key = waveformCacheKey(track.path, track.fileSizeBytes, track.duration);
    const cached = getCachedWaveform(key);
    setPeaks(cached);
    if (cached) return;

    let cancelled = false;
    loadWaveformPeaks(track.path, track.fileSizeBytes, track.duration).then((loaded) => {
      if (!cancelled) {
        setPeaks(loaded);
      }
    });
    return () => {
      cancelled = true;
    };
  }, [track?.path, track?.fileSizeBytes, track?.duration]);

  // Track canvas container width responsively
  useEffect(() => {
    const box = canvasBoxRef.current;
    if (!box) return;
    const update = () => {
      const rect = box.getBoundingClientRect();
      if (rect.width > 0) setCanvasWidth(rect.width);
    };
    update();
    const ro = new ResizeObserver(update);
    ro.observe(box);
    return () => ro.disconnect();
  }, [track !== null]);

  // Draw waveform on canvas
  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas || !track) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    const dpr = window.devicePixelRatio || 1;
    const width = Math.max(1, canvasWidth);
    const height = 34;

    if (canvas.width !== Math.round(width * dpr) || canvas.height !== Math.round(height * dpr)) {
      canvas.width = Math.round(width * dpr);
      canvas.height = Math.round(height * dpr);
    }

    ctx.save();
    ctx.scale(dpr, dpr);
    ctx.clearRect(0, 0, width, height);

    const styles = getComputedStyle(canvas);
    const playedColor = styles.getPropertyValue("--accent").trim() || "#6377f5";
    const unplayedColor = styles.getPropertyValue("--wave-unplayed").trim() || "rgba(255, 255, 255, 0.22)";
    const hoverColor = styles.getPropertyValue("--wave-hover").trim() || "rgba(255, 255, 255, 0.36)";
    const playheadColor = styles.getPropertyValue("--wave-playhead").trim() || "rgba(255, 255, 255, 0.92)";
    const guideColor = styles.getPropertyValue("--wave-guide").trim() || "rgba(255, 255, 255, 0.22)";

    const barCount = Math.max(72, Math.min(260, Math.floor(width / 2.35)));
    const step = width / barCount;
    const barWidth = Math.max(1.1, Math.min(1.5, step * 0.56));
    const midY = height / 2;
    const maxBarHeight = height - 8;

    const bars = resamplePeaks(peaks, barCount);
    const playedX = progress * width;
    const hoverPosX = hoverRatio !== null ? hoverRatio * width : null;

    for (let i = 0; i < barCount; i++) {
      const xCenter = (i + 0.5) * step;
      const barH = Math.max(2.5, bars[i] * maxBarHeight);
      const x = xCenter - barWidth / 2;
      const y = midY - barH / 2;
      const r = barWidth / 2;

      if (xCenter <= playedX) {
        ctx.fillStyle = playedColor;
      } else if (hoverPosX !== null && xCenter <= hoverPosX) {
        ctx.fillStyle = hoverColor;
      } else {
        ctx.fillStyle = unplayedColor;
      }

      ctx.beginPath();
      if (typeof ctx.roundRect === "function") {
        ctx.roundRect(x, y, barWidth, barH, r);
      } else {
        ctx.rect(x, y, barWidth, barH);
      }
      ctx.fill();
    }

    // Hover guide line
    if (hoverPosX !== null) {
      ctx.fillStyle = guideColor;
      ctx.fillRect(hoverPosX - 0.5, 3, 1, height - 6);
    }

    // Playhead line with top & bottom end-caps
    const headX = Math.min(Math.max(3, playedX), width - 3);
    ctx.fillStyle = playheadColor;
    ctx.fillRect(headX - 0.75, 2.5, 1.5, height - 5);

    const capW = 5;
    const capH = 2.6;
    ctx.beginPath();
    if (typeof ctx.roundRect === "function") {
      ctx.roundRect(headX - capW / 2, 1, capW, capH, capH / 2);
      ctx.roundRect(headX - capW / 2, height - 1 - capH, capW, capH, capH / 2);
    } else {
      ctx.rect(headX - capW / 2, 1, capW, capH);
      ctx.rect(headX - capW / 2, height - 1 - capH, capW, capH);
    }
    ctx.fill();

    ctx.restore();
  }, [track, peaks, progress, hoverRatio, canvasWidth, accentColor]);

  const ratioFromClientX = useCallback((clientX: number): { ratio: number; x: number } | null => {
    const box = canvasBoxRef.current;
    if (!box) return null;
    const rect = box.getBoundingClientRect();
    if (rect.width <= 0) return null;
    const x = Math.min(Math.max(0, clientX - rect.left), rect.width);
    return { ratio: x / rect.width, x };
  }, []);

  const handlePointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!track || totalDuration <= 0) return;
    e.currentTarget.setPointerCapture(e.pointerId);
    const pos = ratioFromClientX(e.clientX);
    if (!pos) return;
    isDraggingRef.current = true;
    setDragRatio(pos.ratio);
    setHoverRatio(pos.ratio);
    setHoverX(pos.x);
    onSeek(pos.ratio * totalDuration);
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const pos = ratioFromClientX(e.clientX);
    if (!pos) return;
    setHoverRatio(pos.ratio);
    setHoverX(pos.x);
    if (isDraggingRef.current && totalDuration > 0) {
      setDragRatio(pos.ratio);
      onSeek(pos.ratio * totalDuration);
    }
  };

  const handlePointerUp = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!isDraggingRef.current) return;
    isDraggingRef.current = false;
    if (e.currentTarget.hasPointerCapture(e.pointerId)) {
      e.currentTarget.releasePointerCapture(e.pointerId);
    }
    const pos = ratioFromClientX(e.clientX);
    if (pos && totalDuration > 0) {
      onSeek(pos.ratio * totalDuration);
    }
    setDragRatio(null);
  };

  const handlePointerLeave = () => {
    if (!isDraggingRef.current) {
      setHoverRatio(null);
    }
  };

  const rightTimeLabel = showRemaining
    ? `-${formatDuration(Math.max(0, totalDuration - displayedTime))}`
    : formatDuration(totalDuration);

  const effectiveVolume = isMuted ? 0 : volume;
  const VolumeIcon =
    effectiveVolume <= 0.001 ? VolumeX : effectiveVolume < 0.5 ? Volume1 : Volume2;

  const tooltipLeft = Math.min(Math.max(24, hoverX), Math.max(24, canvasWidth - 24));

  return (
    <footer className="player-bar">
      {track ? (
        <>
          {/* 1. Track Info (compact fixed width, click scrolls & highlights track) */}
          <button
            type="button"
            className="player-track-btn"
            onClick={() => onRevealTrack(track.id)}
            title={tr("Jump to track in list")}
          >
            <div className="art-thumb player-art">
              {track.artworkDataUrl ? (
                <img src={track.artworkDataUrl} alt="" />
              ) : (
                <Music2 size={15} />
              )}
            </div>
            <div className="player-track-meta">
              <div className="player-track-title cell-ellipsis">{track.title}</div>
              <div className="player-track-artist cell-ellipsis">{track.artist}</div>
            </div>
          </button>

          {/* 2. Transport Controls (Previous, Play/Pause, Next — no -15s/+15s) */}
          <div className="player-transport">
            <button
              type="button"
              className="transport-btn"
              onClick={onPrevious}
              disabled={!canPrevious && playbackTime <= 1.5}
              title={tr("Previous Track")}
            >
              <SkipBack size={14} fill="currentColor" />
            </button>
            <button
              type="button"
              className="play-circle"
              onClick={onTogglePlay}
              title={isCurrentLoaded && isPlaying ? `${tr("Pause")} (Space)` : `${tr("Play")} (Space)`}
            >
              {isCurrentLoaded && isPlaying ? (
                <Pause size={14} fill="currentColor" />
              ) : (
                <Play size={14} fill="currentColor" style={{ marginLeft: 1.5 }} />
              )}
            </button>
            <button
              type="button"
              className="transport-btn"
              onClick={onNext}
              disabled={!canNext}
              title={tr("Next Track")}
            >
              <SkipForward size={14} fill="currentColor" />
            </button>
          </div>

          {/* 3. Full-width Interactive Waveform Scrubber */}
          <div className="player-wave-wrap">
            <span className="player-time player-time-left">{formatDuration(displayedTime)}</span>

            <div
              ref={canvasBoxRef}
              className="waveform-canvas-box"
              onPointerDown={handlePointerDown}
              onPointerMove={handlePointerMove}
              onPointerUp={handlePointerUp}
              onPointerCancel={handlePointerUp}
              onPointerLeave={handlePointerLeave}
            >
              <canvas ref={canvasRef} className="waveform-canvas" />
              {hoverRatio !== null && totalDuration > 0 && (
                <div className="waveform-tooltip" style={{ left: tooltipLeft }}>
                  {formatDuration(hoverRatio * totalDuration)}
                </div>
              )}
            </div>

            <button
              type="button"
              className="player-time player-time-right"
              onClick={() => setShowRemaining((v) => !v)}
              title={tr("Toggle remaining / total duration")}
            >
              {rightTimeLabel}
            </button>
          </div>

          {/* 4. Volume & Track Counter / Toast */}
          <div className="player-right">
            <div className="player-volume">
              <button
                type="button"
                className="volume-btn"
                onClick={onToggleMute}
                title={isMuted ? tr("Unmute") : tr("Mute")}
              >
                <VolumeIcon size={14} />
              </button>
              <input
                type="range"
                className="volume-slider"
                min={0}
                max={1}
                step={0.01}
                value={effectiveVolume}
                onChange={(e) => onVolumeChange(Number(e.target.value))}
                aria-label={tr("Volume")}
              />
            </div>

            {toast ? (
              <span className={`toast player-toast ${toast.isError ? "error" : ""}`}>
                {toast.text}
              </span>
            ) : trackCount > 0 ? (
              <span className="player-counter">
                {tr("Tracks: %lld", trackCount)}
                {modifiedCount > 0 ? (
                  <>
                    {" · "}
                    <span className="player-counter-mod">{tr("Modified: %lld", modifiedCount)}</span>
                  </>
                ) : null}
              </span>
            ) : null}
          </div>
        </>
      ) : (
        <>
          <span style={{ color: "var(--text-sec)", fontSize: 11.5 }}>
            {tr("Ready — drop tracks into the window")}
          </span>
          <div className="spacer" />
          {toast && (
            <span className={`toast player-toast ${toast.isError ? "error" : ""}`}>
              {toast.text}
            </span>
          )}
        </>
      )}
    </footer>
  );
};
