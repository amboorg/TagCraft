import React, { forwardRef, memo, useImperativeHandle, useLayoutEffect, useRef, useState } from "react";
import { Check, Loader2, Music2, Volume2 } from "lucide-react";
import { centeredScrollTop, visibleRows } from "../stateLogic";
import { tr } from "../i18n/i18n";
import { useLanguage } from "../i18n/useLanguage";
import { formatDuration, getModifiedFields, TrackState } from "../types";

/** Must match `.track-row` in styles.css */
const ROW_HEIGHT = 52;

export interface TrackListHandle {
  reveal: (trackId: string) => void;
}

interface TrackListProps {
  tracks: TrackState[];
  selectedIds: Set<string>;
  highlightedId: string | null;
  /** Track that is playing now, `null` while paused */
  playingId: string | null;
  onRowClick: (e: React.MouseEvent, id: string) => void;
  onTogglePlay: (track: TrackState) => void;
}

/** Only the rows on screen exist in the DOM, so thousands of tracks with covers stay fast */
export const TrackList = memo(
  forwardRef<TrackListHandle, TrackListProps>(function TrackList(
    { tracks, selectedIds, highlightedId, playingId, onRowClick, onTogglePlay },
    ref
  ) {
    const scrollRef = useRef<HTMLDivElement | null>(null);
    const tracksRef = useRef(tracks);
    tracksRef.current = tracks;
    const [view, setView] = useState({ top: 0, height: 800 });

    const measure = () => {
      const el = scrollRef.current;
      if (!el) return;
      // Whole rows only: scrolling inside one row needs no new render
      const top = Math.floor(el.scrollTop / ROW_HEIGHT) * ROW_HEIGHT;
      const height = el.clientHeight;
      setView((prev) => (prev.top === top && prev.height === height ? prev : { top, height }));
    };

    useLayoutEffect(() => {
      const el = scrollRef.current;
      if (!el) return;
      measure();
      const observer = new ResizeObserver(measure);
      observer.observe(el);
      return () => observer.disconnect();
    }, []);

    useImperativeHandle(ref, () => ({
      reveal: (trackId) => {
        const el = scrollRef.current;
        const index = tracksRef.current.findIndex((t) => t.id === trackId);
        if (!el || index < 0) return;
        const top = centeredScrollTop(index, el.clientHeight, tracksRef.current.length, ROW_HEIGHT);
        // A smooth ride through thousands of rows would take too long
        const isNear = Math.abs(top - el.scrollTop) < 4000;
        el.scrollTo({ top, behavior: isNear ? "smooth" : "auto" });
      },
    }));

    const { start, end } = visibleRows(view.top, view.height, tracks.length, ROW_HEIGHT);
    return (
      <div className="list-scroll" ref={scrollRef} onScroll={measure}>
        <div style={{ height: tracks.length * ROW_HEIGHT, position: "relative" }}>
          <div style={{ position: "absolute", top: start * ROW_HEIGHT, left: 0, right: 0 }}>
            {tracks.slice(start, end).map((track, i) => (
              <TrackRow
                key={track.id}
                track={track}
                number={start + i + 1}
                selected={selectedIds.has(track.id)}
                highlighted={highlightedId === track.id}
                playing={playingId === track.id}
                onRowClick={onRowClick}
                onTogglePlay={onTogglePlay}
              />
            ))}
          </div>
        </div>
      </div>
    );
  })
);

interface TrackRowProps {
  track: TrackState;
  number: number;
  selected: boolean;
  highlighted: boolean;
  playing: boolean;
  onRowClick: (e: React.MouseEvent, id: string) => void;
  onTogglePlay: (track: TrackState) => void;
}

const TrackRow = memo(function TrackRow({
  track,
  number,
  selected,
  highlighted,
  playing,
  onRowClick,
  onTogglePlay,
}: TrackRowProps) {
  useLanguage();
  const diff = getModifiedFields(track.draft, track.original);
  return (
    <div
      data-track-id={track.id}
      className={`track-row ${selected ? "selected" : ""} ${highlighted ? "highlighted" : ""}`}
      onClick={(e) => onRowClick(e, track.id)}
    >
      <button
        className={`row-play ${playing ? "playing" : ""}`}
        onClick={(e) => {
          e.stopPropagation();
          onTogglePlay(track);
        }}
      >
        {playing ? <Volume2 size={13} /> : number}
      </button>

      <div className="art-thumb">
        {track.draft.artwork ? (
          <img src={track.draft.artwork.dataUrl} alt="" />
        ) : (
          <Music2 size={15} />
        )}
        {diff.has("artwork") && <span className="art-mod-dot" />}
      </div>

      <div className="cell-ellipsis">
        <div className={`cell-title cell-ellipsis ${diff.has("title") ? "mod-text" : ""}`}>
          {track.draft.title || track.fileBaseName}
          {track.draft.trackNumber && (
            <span style={{ marginLeft: 6, fontSize: 10, color: "var(--text-ter)" }}>
              #{track.draft.trackNumber}
            </span>
          )}
        </div>
        <div className={`cell-sub cell-ellipsis ${diff.has("artist") ? "mod-text" : ""}`}>
          {track.draft.artist || track.fileName}
        </div>
      </div>

      <div className={`cell-ellipsis ${diff.has("album") ? "mod-text" : ""}`} style={{ fontSize: 12, color: "var(--text-sec)" }}>
        {track.draft.album || "—"}
      </div>

      <div className={diff.has("year") ? "mod-text" : ""} style={{ fontSize: 12, color: "var(--text-sec)", fontVariantNumeric: "tabular-nums" }}>
        {track.draft.year || "—"}
      </div>

      <div className={`cell-ellipsis ${diff.has("genre") ? "mod-text" : ""}`} style={{ fontSize: 11.5, color: "var(--text-sec)" }}>
        {track.draft.genre || "—"}
      </div>

      <div style={{ textAlign: "right" }}>
        <div style={{ fontSize: 11.5, color: "var(--text-sec)", fontVariantNumeric: "tabular-nums" }}>
          {formatDuration(track.properties.duration)}
        </div>
        <div style={{ fontSize: 9.5, color: "var(--text-ter)", fontFamily: "ui-monospace, Consolas, monospace" }}>
          {track.format}
        </div>
      </div>

      <div style={{ textAlign: "right" }}>
        {track.status.kind === "searching" && (
          <span className="badge badge-accent">
            <Loader2 size={10} className="spin" /> {tr("Searching…")}
          </span>
        )}
        {track.status.kind === "matched" && (() => {
          const p = Math.round(track.status.confidence * 100);
          const cls = p >= 80 ? "badge-success" : p >= 62 ? "badge-warning" : "badge-accent";
          return (
            <span className={`badge ${cls}`}>
              {track.status.source} {p}%
            </span>
          );
        })()}
        {track.status.kind === "notFound" && <span className="badge badge-danger">{tr("Not Found")}</span>}
        {track.status.kind === "error" && <span className="badge badge-danger">{tr("Error")}</span>}
        {track.status.kind === "idle" &&
          (track.saveError ? (
            <span className="badge badge-danger">{tr("Save Error")}</span>
          ) : diff.size > 0 ? (
            <span className="badge badge-accent">{tr("Modified")}</span>
          ) : track.lastSavedAt ? (
            <span className="badge badge-success">
              <Check size={10} /> {tr("Saved")}
            </span>
          ) : (
            <span style={{ fontSize: 11, color: "var(--text-ter)" }}>{tr("Ready")}</span>
          ))}
      </div>
    </div>
  );
});
