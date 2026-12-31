import { useEffect, useMemo, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { ChevronDown, ChevronRight, Download, Loader2, Search, Square, Tag } from "lucide-react";
import { tr, trError } from "../i18n/i18n";
import {
  addCandidates,
  applyLyricsResult,
  candidateResult,
  chooseLyrics,
  isFinished,
  lyricsInput,
  rowSource,
  startLyricsRows,
  type LyricsCandidate,
  type LyricsDestination,
  type LyricsFileOutcome,
  type LyricsPreference,
  type LyricsRow,
  type LyricsStatus,
  type LyricsTrackResult,
} from "../lyricsLogic";
import { hasLyricsSource, sourcesSignature, type LyricsSources } from "../lyricsSources";
import { formatDuration, type TrackState } from "../types";
import { ScopeToggle } from "./BatchToolsModals";
import { LyricsEndpointField, LyricsSourceToggles } from "./LyricsSourceControls";

const DESTINATIONS: { value: LyricsDestination; label: string }[] = [
  { value: "tags", label: "Embed in audio tags" },
  { value: "sidecar", label: "Save .lrc next to file" },
  { value: "both", label: "Both" },
];

const PREFERENCES: { value: LyricsPreference; label: string }[] = [
  { value: "preferSynced", label: "Prefer synced (LRC), fallback to plain" },
  { value: "syncedOnly", label: "Synced only" },
  { value: "plainOnly", label: "Plain only" },
];

const BADGES: Partial<Record<LyricsStatus, { label: string; style: string }>> = {
  synced: { label: "Synced", style: "badge-success" },
  plain: { label: "Plain", style: "badge-accent" },
  instrumental: { label: "Instrumental", style: "badge-muted" },
  notFound: { label: "Not Found", style: "badge-warning" },
  skipped: { label: "Skipped", style: "badge-muted" },
  failed: { label: "Error", style: "badge-danger" },
};

function StatusBadge({ status }: { status: LyricsStatus }) {
  if (status === "searching") return <Loader2 size={14} className="spin" />;
  const badge = BADGES[status];
  return badge ? <span className={`badge ${badge.style}`}>{tr(badge.label)}</span> : null;
}

function SourceBadge({ source }: { source: string }) {
  return <span className="badge badge-muted">{source === "Custom" ? tr("Custom") : source}</span>;
}

/** Nothing here changes tags or files by itself: `onStage` changes drafts, "Save .lrc Files" writes. */
export function FetchLyricsModal({
  tracks,
  selectedTracks,
  isFileOpBusy,
  sources,
  onSourcesChange,
  onNotify,
  onStage,
  onBeginSave,
  onEndSave,
  onClose,
}: {
  tracks: TrackState[];
  selectedTracks: TrackState[];
  isFileOpBusy: boolean;
  sources: LyricsSources;
  onSourcesChange: (next: LyricsSources) => void;
  onNotify: (msg: string, isError?: boolean) => void;
  onStage: (rows: LyricsRow[], overwrite: boolean) => void;
  onBeginSave: () => boolean;
  onEndSave: () => void;
  onClose: () => void;
}) {
  const [onlySelected, setOnlySelected] = useState(selectedTracks.length > 1);
  const [destination, setDestination] = useState<LyricsDestination>("tags");
  const [preference, setPreference] = useState<LyricsPreference>("preferSynced");
  const [overwrite, setOverwrite] = useState(false);
  const [rows, setRows] = useState<LyricsRow[]>([]);
  const [running, setRunning] = useState(false);
  const [openId, setOpenId] = useState<string | null>(null);
  const [showEndpoint, setShowEndpoint] = useState(false);
  const [loadingId, setLoadingId] = useState<string | null>(null);

  const runRef = useRef<string | null>(null);
  const listenerRef = useRef<Promise<() => void> | null>(null);

  useEffect(() => {
    const listener = listen<{ runId: string; payload: LyricsTrackResult }>("lyrics-result", (ev) => {
      if (ev.payload.runId !== runRef.current) return;
      setRows((prev) => applyLyricsResult(prev, ev.payload.payload));
    });
    listenerRef.current = listener;
    return () => {
      void listener.then((unlisten) => unlisten());
      if (runRef.current) void invoke("cancel_lyrics", { runId: runRef.current });
      runRef.current = null;
    };
  }, []);

  const signature = sourcesSignature(sources);
  useEffect(() => {
    if (runRef.current) void invoke("cancel_lyrics", { runId: runRef.current });
    runRef.current = null;
    setRunning(false);
    setRows([]);
    setOpenId(null);
  }, [signature]);

  const targets = useMemo(
    () => (onlySelected && selectedTracks.length > 0 ? selectedTracks : tracks),
    [onlySelected, selectedTracks, tracks]
  );
  const toTags = destination !== "sidecar";
  const toSidecar = destination !== "tags";
  const forTags = rows.filter((r) => r.wantsTags && r.text);
  const forFiles = rows.filter((r) => r.wantsSidecar && r.text);
  const finished = rows.filter(isFinished).length;
  const found = rows.filter((r) => r.text).length;

  const stop = () => {
    if (runRef.current) void invoke("cancel_lyrics", { runId: runRef.current });
    runRef.current = null;
    setRunning(false);
    // Keeps what was found so far
    setRows((prev) => prev.filter(isFinished));
  };

  /** Results belong to the options they were found with */
  const change = <T,>(set: (value: T) => void) => (value: T) => {
    runRef.current = null;
    set(value);
    setRows([]);
    setOpenId(null);
  };

  const start = async () => {
    const runId = crypto.randomUUID();
    runRef.current = runId;
    setOpenId(null);
    setRows(startLyricsRows(targets));
    setRunning(true);
    try {
      await listenerRef.current;
      await invoke("fetch_lyrics", {
        runId,
        inputs: targets.map(lyricsInput),
        options: { toTags, toSidecar, preference, overwrite },
        sources,
      });
    } catch (e) {
      if (runRef.current === runId) onNotify(tr("Error: %@", trError(e)), true);
    }
    if (runRef.current === runId) setRunning(false);
  };

  const updateRow = (id: string, update: (row: LyricsRow) => LyricsRow) =>
    setRows((prev) => prev.map((r) => (r.trackId === id ? update(r) : r)));

  const loadMore = async (id: string) => {
    const track = tracks.find((t) => t.id === id);
    if (!track) return;
    const runId = runRef.current;
    setLoadingId(id);
    try {
      const more = await invoke<LyricsCandidate[]>("search_lyrics", {
        input: lyricsInput(track),
        sources,
        preference,
      });
      if (runRef.current === runId) updateRow(id, (r) => addCandidates(r, more));
    } catch (e) {
      onNotify(tr("Error: %@", trError(e)), true);
    } finally {
      setLoadingId(null);
    }
  };

  const stage = () => {
    onStage(forTags, overwrite);
    const ids = new Set(forTags.map((r) => r.trackId));
    setRows((prev) => prev.map((r) => (ids.has(r.trackId) ? { ...r, wantsTags: false, stagedText: r.text } : r)));
  };

  const saveFiles = async () => {
    const paths = new Map(tracks.map((t) => [t.id, t.path]));
    const inputs = forFiles.flatMap((r) => {
      const path = paths.get(r.trackId);
      return path && r.text ? [{ id: r.trackId, path, text: r.text }] : [];
    });
    if (!onBeginSave()) return;
    try {
      const outcomes = await invoke<LyricsFileOutcome[]>("save_lyrics_files", { inputs, overwrite });
      const saved = new Set(outcomes.filter((o) => o.outcome === "saved").map((o) => o.id));
      const failed = outcomes.filter((o) => o.error).length;
      setRows((prev) =>
        prev.map((r) => (saved.has(r.trackId) ? { ...r, wantsSidecar: false, sidecarSaved: true } : r))
      );
      onNotify(
        tr("Saved .lrc files: %lld, skipped: %lld, errors: %lld", saved.size, outcomes.length - saved.size - failed, failed),
        failed > 0
      );
    } catch (e) {
      onNotify(tr("Error: %@", trError(e)), true);
    } finally {
      onEndSave();
    }
  };

  const details = (row: LyricsRow) => {
    if (!isFinished(row)) return null;
    if (row.status === "skipped") {
      return (
        <>
          <div className="lyrics-note">{tr("This track already has lyrics")}</div>
          {row.existing && <pre className="lyrics-text">{row.existing}</pre>}
        </>
      );
    }
    return (
      <>
        {row.error && <div className="lyrics-note">{trError(row.error)}</div>}
        {row.status === "instrumental" && <div className="lyrics-note">{tr("Instrumental — no lyrics")}</div>}
        {row.text && <pre className="lyrics-text">{row.text}</pre>}
        {row.loadedMore && row.candidates.length === 0 && (
          <div className="lyrics-note">{tr("No other results")}</div>
        )}
        {(row.loadedMore || row.candidates.length > 1) &&
          row.candidates.map((c) => {
            const { status } = candidateResult(c, preference);
            return (
              <label key={c.id} className="lyrics-candidate">
                <input
                  type="radio"
                  name={`lyrics-${row.trackId}`}
                  checked={row.selectedId === c.id}
                  disabled={status === "notFound"}
                  onChange={() => updateRow(row.trackId, (r) => chooseLyrics(r, c, preference, overwrite))}
                />
                <span className="lyrics-candidate-name">
                  {[c.artist, c.title, c.album].filter(Boolean).join(" — ")}
                </span>
                {c.duration !== null && <span className="lyrics-note">{formatDuration(c.duration)}</span>}
                <SourceBadge source={c.source} />
                <StatusBadge status={status} />
              </label>
            );
          })}
        {!row.loadedMore && (
          <div>
            <button className="btn" disabled={loadingId !== null} onClick={() => loadMore(row.trackId)}>
              {loadingId === row.trackId ? <Loader2 size={13} className="spin" /> : <Search size={13} />}{" "}
              {tr("Show Other Results")}
            </button>
          </div>
        )}
      </>
    );
  };

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card" style={{ width: 740, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "flex-start", gap: 12 }}>
          <div>
            <div style={{ fontSize: 15.5, fontWeight: 600 }}>{tr("Fetch Lyrics")}</div>
            <div style={{ fontSize: 11.5, color: "var(--text-sec)", marginTop: 2 }}>
              {tr("Search lyrics services and check the results. Tags change on disk only after you Save.")}
            </div>
          </div>
          <fieldset className="lyrics-options" disabled={running}>
            <ScopeToggle
              selectedCount={selectedTracks.length}
              totalCount={tracks.length}
              onlySelected={onlySelected}
              onChange={change(setOnlySelected)}
            />
          </fieldset>
        </div>

        <fieldset className="lyrics-options" disabled={running}>
          <div className="seg-control" style={{ width: "100%" }}>
            {DESTINATIONS.map((d) => (
              <button
                key={d.value}
                type="button"
                className={`seg-btn ${destination === d.value ? "active" : ""}`}
                style={{ flex: 1 }}
                onClick={() => change(setDestination)(d.value)}
              >
                {tr(d.label)}
              </button>
            ))}
          </div>
          <div style={{ display: "flex", alignItems: "center", gap: 16, fontSize: 12, marginTop: 10 }}>
            <select
              className="field-input"
              style={{ width: "auto" }}
              aria-label={tr("Format:")}
              value={preference}
              onChange={(e) => change(setPreference)(e.target.value as LyricsPreference)}
            >
              {PREFERENCES.map((p) => (
                <option key={p.value} value={p.value}>{tr(p.label)}</option>
              ))}
            </select>
            <label style={{ display: "flex", alignItems: "center", gap: 6 }}>
              <input type="checkbox" checked={overwrite} onChange={(e) => change(setOverwrite)(e.target.checked)} />
              {tr("Overwrite existing lyrics / .lrc")}
            </label>
          </div>
          <div style={{ display: "flex", alignItems: "center", gap: 14, fontSize: 12, marginTop: 10 }}>
            <span className="lyrics-note">{tr("Sources:")}</span>
            <LyricsSourceToggles sources={sources} onChange={onSourcesChange} />
            <button
              type="button"
              className="btn"
              style={{ marginLeft: "auto" }}
              aria-expanded={showEndpoint}
              onClick={() => setShowEndpoint((v) => !v)}
            >
              {tr("Custom URL…")}
            </button>
          </div>
          {showEndpoint && (
            <div style={{ marginTop: 8 }}>
              <LyricsEndpointField sources={sources} onChange={onSourcesChange} />
            </div>
          )}
        </fieldset>

        <div className="preview-list" style={{ height: 330 }}>
          {rows.length === 0 && (
            <div className="lyrics-note" style={{ margin: "auto" }}>
              {tr("Click a track in the results to read its lyrics or pick another version.")}
            </div>
          )}
          {rows.map((row) => (
            <div key={row.trackId} className="preview-row lyrics-row">
              <button
                type="button"
                className="lyrics-row-header"
                aria-expanded={openId === row.trackId}
                onClick={() => setOpenId(openId === row.trackId ? null : row.trackId)}
              >
                {openId === row.trackId ? <ChevronDown size={13} /> : <ChevronRight size={13} />}
                <span className="lyrics-candidate-name">
                  <span style={{ fontWeight: 500 }}>{row.title}</span>
                  <span style={{ color: "var(--text-sec)" }}>{row.artist && ` — ${row.artist}`}</span>
                </span>
                {rowSource(row) && <SourceBadge source={rowSource(row)!} />}
                <StatusBadge status={row.status} />
              </button>
              {openId === row.trackId && details(row)}
            </div>
          ))}
        </div>

        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 8 }}>
          <div className="lyrics-note">
            {rows.length > 0 && tr("Checked: %lld of %lld, found: %lld", finished, rows.length, found)}
          </div>
          <div style={{ display: "flex", gap: 8 }}>
            <button className="btn" onClick={onClose}>{tr("Done")}</button>
            {running ? (
              <button className="btn" onClick={stop}>
                <Square size={12} /> {tr("Stop search")}
              </button>
            ) : (
              <button
                className={`btn ${forTags.length + forFiles.length === 0 ? "btn-primary" : ""}`}
                disabled={targets.length === 0 || !hasLyricsSource(sources)}
                onClick={start}
              >
                <Search size={13} /> {tr("Find Lyrics")}
              </button>
            )}
            {toSidecar && (
              <button
                className="btn btn-primary"
                disabled={forFiles.length === 0 || running || isFileOpBusy}
                onClick={saveFiles}
              >
                <Download size={13} /> {tr("Save .lrc Files (%lld)", forFiles.length)}
              </button>
            )}
            {toTags && (
              <button className="btn btn-primary" disabled={forTags.length === 0 || running} onClick={stage}>
                <Tag size={13} /> {tr("Add to Tags (%lld)", forTags.length)}
              </button>
            )}
          </div>
        </div>
      </div>
    </div>
  );
}
