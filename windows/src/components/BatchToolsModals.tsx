import React, { useEffect, useMemo, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { open as openDialog, save as saveDialog } from "@tauri-apps/plugin-dialog";
import { AlertTriangle, ArrowRight, Copy, Download, FolderOpen } from "lucide-react";
import {
  AudioMetadata,
  BatchFindReplaceOptions,
  BatchFindReplacePreview,
  BatchTextFieldScope,
  BatchTextTransform,
  CollisionPolicy,
  FilenameParsePreviewItem,
  OrganizeExecutionSummary,
  OrganizeMode,
  OrganizePreviewItem,
  OrganizeRequest,
  TracklistExportFormat,
  TrackState,
} from "../types";
import { canApplyPreview, PREVIEW_DEBOUNCE_MS } from "../stateLogic";

const FILENAME_PRESETS = [
  "%track% - %artist% - %title%",
  "%track% - %title%",
  "%artist% - %title%",
  "%album%/%track% - %title%",
  "%artist%/%year% - %album%/%track% - %title%",
  "%artist%/%album%/%disc%-%track% - %title%",
];

const FILENAME_TOKENS = [
  "%track%",
  "%disc%",
  "%artist%",
  "%albumartist%",
  "%album%",
  "%title%",
  "%year%",
  "%genre%",
  "%ignore%",
];

const ORGANIZE_PRESETS = [
  "%albumartist%/%year% - %album%/%track% - %title%",
  "%albumartist%/%year% - %album%/%disc%-%track% - %title%",
  "%artist%/%album%/%track% - %title%",
  "%genre%/%artist%/%album%/%track% - %title%",
  "%albumartist%/%album%/%track% - %artist% - %title%",
];

const FIELD_SCOPE_OPTIONS: { value: BatchTextFieldScope; label: string }[] = [
  { value: "allText", label: "All text fields" },
  { value: "title", label: "Title" },
  { value: "artist", label: "Artist" },
  { value: "album", label: "Album" },
  { value: "albumArtist", label: "Album Artist" },
  { value: "genre", label: "Genre" },
  { value: "comment", label: "Comment" },
];

const TRANSFORM_OPTIONS: { value: BatchTextTransform; label: string }[] = [
  { value: "titleCase", label: "Title Case" },
  { value: "sentenceCase", label: "Sentence case" },
  { value: "uppercase", label: "UPPERCASE" },
  { value: "lowercase", label: "lowercase" },
  { value: "trimCollapse", label: "Trim & collapse spaces" },
  { value: "swapArtistTitle", label: "Swap Artist ↔ Title" },
];

function stripArtwork(meta: AudioMetadata): AudioMetadata {
  return { ...meta, artwork: null };
}

function parentDirOfPath(filePath: string): string {
  const norm = filePath.replace(/\\/g, "/");
  const idx = norm.lastIndexOf("/");
  if (idx <= 0) return filePath;
  const usesBackslash = filePath.includes("\\");
  const dir = norm.slice(0, idx);
  return usesBackslash ? dir.replace(/\//g, "\\") : dir;
}

function ScopeToggle({
  selectedCount,
  totalCount,
  onlySelected,
  onChange,
}: {
  selectedCount: number;
  totalCount: number;
  onlySelected: boolean;
  onChange: (next: boolean) => void;
}) {
  if (selectedCount === 0) return null;
  return (
    <div className="seg-control">
      <button
        type="button"
        className={`seg-btn ${onlySelected ? "active" : ""}`}
        onClick={() => onChange(true)}
      >
        Selected ({selectedCount})
      </button>
      <button
        type="button"
        className={`seg-btn ${!onlySelected ? "active" : ""}`}
        onClick={() => onChange(false)}
      >
        All ({totalCount})
      </button>
    </div>
  );
}

// MARK: - 1. Tags from Filename / Path Modal

export function FilenameToTagsModal({
  tracks,
  selectedTracks,
  onApply,
  onClose,
}: {
  tracks: TrackState[];
  selectedTracks: TrackState[];
  onApply: (updates: Map<string, AudioMetadata>, matchedCount: number, unmatchedCount: number) => void;
  onClose: () => void;
}) {
  const [pattern, setPattern] = useState("%track% - %artist% - %title%");
  const [overwriteExisting, setOverwriteExisting] = useState(false);
  const [onlySelected, setOnlySelected] = useState(selectedTracks.length > 0);
  const [items, setItems] = useState<FilenameParsePreviewItem[]>([]);
  const [isPreviewStale, setIsPreviewStale] = useState(true);

  const targets = useMemo(
    () => (onlySelected && selectedTracks.length > 0 ? selectedTracks : tracks),
    [onlySelected, selectedTracks, tracks]
  );

  useEffect(() => {
    let cancelled = false;
    setIsPreviewStale(true);
    const timer = window.setTimeout(() => {
      const payload = targets.map((t) => ({
        id: t.id,
        path: t.path,
        fileName: t.fileName,
        current: stripArtwork(t.draft),
      }));
      invoke<FilenameParsePreviewItem[]>("preview_filename_to_tags", {
        tracks: payload,
        pattern,
        overwriteExisting,
      })
        .then((res) => {
          if (!cancelled) {
            setItems(res);
            setIsPreviewStale(false);
          }
        })
        .catch(() => {
          if (!cancelled) {
            setItems([]);
            setIsPreviewStale(false);
          }
        });
    }, PREVIEW_DEBOUNCE_MS);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [targets, pattern, overwriteExisting]);

  const matchedCount = useMemo(() => items.filter((i) => i.matched).length, [items]);
  const actionableCount = useMemo(() => items.filter((i) => i.hasApplicableChanges).length, [items]);
  const canStage = canApplyPreview(isPreviewStale, false, actionableCount);

  const handleApply = () => {
    if (!canStage) return;
    const updates = new Map<string, AudioMetadata>();
    let unmatched = 0;
    for (const item of items) {
      if (!item.matched) {
        unmatched++;
      } else if (item.hasApplicableChanges) {
        updates.set(item.id, item.resultingMetadata);
      }
    }
    onApply(updates, updates.size, unmatched);
    onClose();
  };

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card" style={{ width: 720, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "flex-start", gap: 12 }}>
          <div>
            <div style={{ fontSize: 15.5, fontWeight: 600 }}>Tags from Filename / Path</div>
            <div style={{ fontSize: 11.5, color: "var(--text-sec)", marginTop: 2 }}>
              Changes are staged in preview diff — nothing is written to disk until you Save.
            </div>
          </div>
          <ScopeToggle
            selectedCount={selectedTracks.length}
            totalCount={tracks.length}
            onlySelected={onlySelected}
            onChange={setOnlySelected}
          />
        </div>

        <input
          className="field-input"
          style={{ fontFamily: "ui-monospace, Consolas, monospace", fontSize: 12.5 }}
          value={pattern}
          onChange={(e) => setPattern(e.target.value)}
          placeholder="%artist%/%year% - %album%/%track% - %title%"
        />

        <div className="chip-strip">
          {FILENAME_PRESETS.map((preset) => (
            <button
              key={preset}
              type="button"
              className={`preset-pill ${pattern === preset ? "active" : ""}`}
              onClick={() => setPattern(preset)}
            >
              {preset}
            </button>
          ))}
        </div>

        <div style={{ display: "flex", alignItems: "center", gap: 5, flexWrap: "wrap" }}>
          <span style={{ fontSize: 10.5, color: "var(--text-sec)" }}>Tokens:</span>
          {FILENAME_TOKENS.map((tok) => (
            <button
              key={tok}
              type="button"
              className="token-pill"
              onClick={() => setPattern((p) => p + tok)}
            >
              {tok}
            </button>
          ))}
        </div>

        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
          <label style={{ display: "flex", alignItems: "center", gap: 7, fontSize: 12, cursor: "pointer" }}>
            <input
              type="checkbox"
              checked={overwriteExisting}
              onChange={(e) => setOverwriteExisting(e.target.checked)}
            />
            Overwrite existing fields
          </label>
          <span style={{ fontSize: 11.5, fontWeight: 600, color: matchedCount > 0 ? "var(--accent)" : "var(--text-sec)" }}>
            Matched {matchedCount}/{targets.length} · {actionableCount} to update
          </span>
        </div>

        <div className="preview-list" style={{ height: 250 }}>
          {items.slice(0, 100).map((item) => (
            <div key={item.id} className="preview-row">
              <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 8 }}>
                <span className="mono-path cell-ellipsis">{item.relativeDisplayPath}</span>
                {!item.matched ? (
                  <span className="badge badge-warning">No match</span>
                ) : item.hasApplicableChanges ? (
                  <span className="badge badge-success">Will update</span>
                ) : (
                  <span style={{ fontSize: 10, color: "var(--text-ter)" }}>Unchanged</span>
                )}
              </div>
              {item.matched && item.changes.length > 0 && (
                <div style={{ display: "flex", flexWrap: "wrap", gap: 10, marginTop: 4, fontSize: 11 }}>
                  {item.changes.map((c) => (
                    <span key={String(c.field)}>
                      <span style={{ color: "var(--text-sec)" }}>{c.fieldLabel}: </span>
                      <span style={{ color: c.willApply ? "var(--accent)" : "var(--text-sec)", fontWeight: c.willApply ? 600 : 400 }}>
                        {c.parsedValue}
                      </span>
                    </span>
                  ))}
                </div>
              )}
            </div>
          ))}
        </div>

        <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
          <button className="btn" onClick={onClose}>Cancel</button>
          <button className="btn btn-primary" disabled={!canStage} onClick={handleApply}>
            Stage Changes ({actionableCount})
          </button>
        </div>
      </div>
    </div>
  );
}

// MARK: - 2. Batch Find & Replace + Transform Modal

export function FindReplaceModal({
  tracks,
  selectedTracks,
  onApply,
  onClose,
}: {
  tracks: TrackState[];
  selectedTracks: TrackState[];
  onApply: (updates: Map<string, AudioMetadata>, totalMatches: number) => void;
  onClose: () => void;
}) {
  const [onlySelected, setOnlySelected] = useState(selectedTracks.length > 0);
  const [options, setOptions] = useState<BatchFindReplaceOptions>({
    scope: "allText",
    find: "",
    replace: "",
    caseSensitive: false,
    useRegex: false,
    wholeWord: false,
    transform: "none",
  });
  const [preview, setPreview] = useState<BatchFindReplacePreview>({
    regexError: null,
    totalMatches: 0,
    affectedTracks: [],
  });
  const [isPreviewStale, setIsPreviewStale] = useState(true);

  const targets = useMemo(
    () => (onlySelected && selectedTracks.length > 0 ? selectedTracks : tracks),
    [onlySelected, selectedTracks, tracks]
  );

  useEffect(() => {
    let cancelled = false;
    setIsPreviewStale(true);
    const timer = window.setTimeout(() => {
      const payload = targets.map((t) => ({
        id: t.id,
        fileName: t.fileName,
        current: stripArtwork(t.draft),
      }));
      invoke<BatchFindReplacePreview>("preview_batch_find_replace", {
        tracks: payload,
        options,
      })
        .then((res) => {
          if (!cancelled) {
            setPreview(res);
            setIsPreviewStale(false);
          }
        })
        .catch((err) => {
          if (!cancelled) {
            setPreview({ regexError: String(err), totalMatches: 0, affectedTracks: [] });
            setIsPreviewStale(false);
          }
        });
    }, PREVIEW_DEBOUNCE_MS);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [targets, options]);

  const canStage = canApplyPreview(
    isPreviewStale,
    Boolean(preview.regexError),
    preview.affectedTracks.length
  );

  const handleApply = () => {
    if (!canStage) return;
    const updates = new Map<string, AudioMetadata>();
    for (const diff of preview.affectedTracks) {
      updates.set(diff.id, diff.resultingMetadata);
    }
    onApply(updates, preview.totalMatches);
    onClose();
  };

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card" style={{ width: 740, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "flex-start", gap: 12 }}>
          <div>
            <div style={{ fontSize: 15.5, fontWeight: 600 }}>Find & Replace / Transform</div>
            <div style={{ fontSize: 11.5, color: "var(--text-sec)", marginTop: 2 }}>
              Preview affected tags before staging changes. Untouched fields remain bit-exact.
            </div>
          </div>
          <ScopeToggle
            selectedCount={selectedTracks.length}
            totalCount={tracks.length}
            onlySelected={onlySelected}
            onChange={setOnlySelected}
          />
        </div>

        <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 10, flexWrap: "wrap" }}>
          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <span style={{ fontSize: 12, color: "var(--text-sec)", width: 52, textAlign: "right" }}>Field:</span>
            <select
              className="field-input"
              style={{ width: 185, padding: "5px 8px" }}
              value={options.scope}
              onChange={(e) => setOptions({ ...options, scope: e.target.value as BatchTextFieldScope })}
            >
              {FIELD_SCOPE_OPTIONS.map((opt) => (
                <option key={opt.value} value={opt.value}>
                  {opt.label}
                </option>
              ))}
            </select>
          </div>

          <div style={{ display: "flex", alignItems: "center", gap: 14, fontSize: 12 }}>
            <label style={{ display: "flex", alignItems: "center", gap: 5, cursor: "pointer" }}>
              <input
                type="checkbox"
                checked={options.caseSensitive}
                onChange={(e) => setOptions({ ...options, caseSensitive: e.target.checked })}
              />
              Case sensitive
            </label>
            <label style={{ display: "flex", alignItems: "center", gap: 5, cursor: "pointer" }}>
              <input
                type="checkbox"
                checked={options.useRegex}
                onChange={(e) => setOptions({ ...options, useRegex: e.target.checked })}
              />
              Regex
            </label>
            <label style={{ display: "flex", alignItems: "center", gap: 5, cursor: "pointer" }}>
              <input
                type="checkbox"
                checked={options.wholeWord}
                onChange={(e) => setOptions({ ...options, wholeWord: e.target.checked })}
              />
              Whole word
            </label>
          </div>
        </div>

        <div style={{ display: "flex", flexDirection: "column", gap: 7 }}>
          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <span style={{ fontSize: 12, color: "var(--text-sec)", width: 52, textAlign: "right" }}>Find:</span>
            <input
              className="field-input"
              style={options.useRegex ? { fontFamily: "ui-monospace, Consolas, monospace" } : undefined}
              value={options.find}
              onChange={(e) => setOptions({ ...options, find: e.target.value })}
              placeholder={options.useRegex ? "e.g. \\((\\d{4}) Remaster\\)" : "Text to find…"}
            />
          </div>
          <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
            <span style={{ fontSize: 12, color: "var(--text-sec)", width: 52, textAlign: "right" }}>Replace:</span>
            <input
              className="field-input"
              style={options.useRegex ? { fontFamily: "ui-monospace, Consolas, monospace" } : undefined}
              value={options.replace}
              onChange={(e) => setOptions({ ...options, replace: e.target.value })}
              placeholder={options.useRegex ? "Replacement (supports $1, $2…)" : "Replace with…"}
            />
          </div>
        </div>

        {preview.regexError && (
          <div className="inline-error">
            <AlertTriangle size={14} />
            <span>Invalid regex: {preview.regexError}</span>
          </div>
        )}

        <div>
          <div style={{ fontSize: 11, color: "var(--text-sec)", marginBottom: 5 }}>Quick Transforms:</div>
          <div className="chip-strip">
            {TRANSFORM_OPTIONS.map((t) => {
              const active = options.transform === t.value;
              return (
                <button
                  key={t.value}
                  type="button"
                  className={`preset-pill ${active ? "active" : ""}`}
                  style={{ fontFamily: "inherit", fontSize: 11.5 }}
                  onClick={() => setOptions({ ...options, transform: active ? "none" : t.value })}
                >
                  {t.label}
                </button>
              );
            })}
          </div>
        </div>

        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
          <span style={{ fontSize: 11.5, color: "var(--text-sec)" }}>Preview (before → after):</span>
          <span style={{ fontSize: 11.5, fontWeight: 600, color: preview.affectedTracks.length > 0 ? "var(--accent)" : "var(--text-sec)" }}>
            {preview.totalMatches} matches · {preview.affectedTracks.length} of {targets.length} tracks affected
          </span>
        </div>

        <div className="preview-list" style={{ height: 220 }}>
          {preview.affectedTracks.length === 0 ? (
            <div style={{ height: "100%", display: "flex", alignItems: "center", justifyContent: "center", color: "var(--text-sec)", fontSize: 12 }}>
              {options.find === "" && options.transform === "none"
                ? "Enter a search term or pick a quick transform to preview changes."
                : "No tracks would be modified."}
            </div>
          ) : (
            preview.affectedTracks.slice(0, 100).map((item) => (
              <div key={item.id} className="preview-row">
                <div className="mono-path cell-ellipsis" style={{ marginBottom: 4 }}>{item.fileName}</div>
                {item.fieldDiffs.map((d) => (
                  <div key={String(d.field)} style={{ display: "flex", alignItems: "center", gap: 6, fontSize: 11.5, marginTop: 2 }}>
                    <span style={{ width: 82, flexShrink: 0, fontSize: 10.5, fontWeight: 600, color: "var(--text-sec)" }}>
                      {d.fieldLabel}
                    </span>
                    <span className="cell-ellipsis" style={{ color: "var(--text-sec)", textDecoration: d.before ? "line-through" : "none" }}>
                      {d.before || "∅"}
                    </span>
                    <ArrowRight size={11} color="var(--success)" style={{ flexShrink: 0 }} />
                    <span className="cell-ellipsis" style={{ color: "var(--success)", fontWeight: 500 }}>
                      {d.after || "∅"}
                    </span>
                  </div>
                ))}
              </div>
            ))
          )}
        </div>

        <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
          <button className="btn" onClick={onClose}>Cancel</button>
          <button
            className="btn btn-primary"
            disabled={!canStage}
            onClick={handleApply}
          >
            Stage Changes ({preview.affectedTracks.length})
          </button>
        </div>
      </div>
    </div>
  );
}

// MARK: - 3. Organize / Move to Folders Modal

export function OrganizeFilesModal({
  tracks,
  selectedTracks,
  openedFolders,
  isFileOpBusy,
  onNotify,
  onBeginOrganize,
  onEndOrganize,
  onExecuted,
  onBeforeMove,
  onClose,
}: {
  tracks: TrackState[];
  selectedTracks: TrackState[];
  openedFolders: string[];
  isFileOpBusy: boolean;
  onNotify: (text: string, isError?: boolean) => void;
  onBeginOrganize: () => boolean;
  onEndOrganize: () => void;
  onBeforeMove: (movingIds: Set<string>) => void;
  onExecuted: (summary: OrganizeExecutionSummary, mode: OrganizeMode) => void;
  onClose: () => void;
}) {
  const [onlySelected, setOnlySelected] = useState(selectedTracks.length > 0);
  const [destinationRoot, setDestinationRoot] = useState<string>(() => {
    const first = selectedTracks[0] ?? tracks[0];
    return first ? parentDirOfPath(first.path) : "";
  });
  const [template, setTemplate] = useState("%albumartist%/%year% - %album%/%track% - %title%");
  const [mode, setMode] = useState<OrganizeMode>("move");
  const [collisionPolicy, setCollisionPolicy] = useState<CollisionPolicy>("suffix");
  const [removeEmptySourceFolders, setRemoveEmptySourceFolders] = useState(false);
  const [previewItems, setPreviewItems] = useState<OrganizePreviewItem[]>([]);
  const [isPreviewStale, setIsPreviewStale] = useState(true);
  const [isRunning, setIsRunning] = useState(false);

  const targets = useMemo(
    () => (onlySelected && selectedTracks.length > 0 ? selectedTracks : tracks),
    [onlySelected, selectedTracks, tracks]
  );

  useEffect(() => {
    if (!destinationRoot.trim()) {
      setPreviewItems([]);
      setIsPreviewStale(false);
      return;
    }
    let cancelled = false;
    setIsPreviewStale(true);
    const timer = window.setTimeout(() => {
      const payload = targets.map((t) => ({
        id: t.id,
        path: t.path,
        fileBaseName: t.fileBaseName,
        current: stripArtwork(t.draft),
      }));
      invoke<OrganizePreviewItem[]>("preview_organize_files", {
        tracks: payload,
        destinationRoot,
        template,
        collisionPolicy,
      })
        .then((res) => {
          if (!cancelled) {
            setPreviewItems(res);
            setIsPreviewStale(false);
          }
        })
        .catch(() => {
          if (!cancelled) {
            setPreviewItems([]);
            setIsPreviewStale(false);
          }
        });
    }, PREVIEW_DEBOUNCE_MS);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [targets, destinationRoot, template, collisionPolicy]);

  const actionableCount = useMemo(
    () => previewItems.filter((i) => i.status === "ready" || i.status === "collisionSuffix").length,
    [previewItems]
  );
  const canRunOrganize =
    Boolean(destinationRoot.trim()) &&
    canApplyPreview(isPreviewStale, false, actionableCount) &&
    !isRunning &&
    !isFileOpBusy;
  const collisionCount = useMemo(
    () => previewItems.filter((i) => i.status === "collisionSuffix" || i.status === "collisionSkip").length,
    [previewItems]
  );

  const pickDestination = async () => {
    const res = await openDialog({
      multiple: false,
      directory: true,
      title: "Select destination root folder",
    });
    if (typeof res === "string") setDestinationRoot(res);
  };

  const handleRun = async () => {
    if (!canRunOrganize) return;
    if (!onBeginOrganize()) return;
    setIsRunning(true);
    try {
      if (mode === "move") {
        onBeforeMove(new Set(targets.map((t) => t.id)));
      }
      const request: OrganizeRequest = {
        tracks: targets.map((t) => ({
          id: t.id,
          path: t.path,
          fileBaseName: t.fileBaseName,
          current: stripArtwork(t.draft),
        })),
        destinationRoot,
        template,
        mode,
        collisionPolicy,
        removeEmptySourceFolders: mode === "move" && removeEmptySourceFolders,
        openedFolders,
      };
      const summary = await invoke<OrganizeExecutionSummary>("execute_organize_files", {
        request,
      });
      onExecuted(summary, mode);
      onClose();
    } catch (e) {
      onNotify(`Organize error: ${String(e)}`, true);
    } finally {
      onEndOrganize();
      setIsRunning(false);
    }
  };

  return (
    <div className="modal-backdrop" onClick={() => { if (!isRunning) onClose(); }}>
      <div className="modal-card" style={{ width: 780, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "flex-start", gap: 12 }}>
          <div>
            <div style={{ fontSize: 15.5, fontWeight: 600 }}>Organize / Move to Folders</div>
            <div style={{ fontSize: 11.5, color: "var(--text-sec)", marginTop: 2 }}>
              Preview destination paths and collisions before moving or copying files on disk.
            </div>
          </div>
          <ScopeToggle
            selectedCount={selectedTracks.length}
            totalCount={tracks.length}
            onlySelected={onlySelected}
            onChange={setOnlySelected}
          />
        </div>

        <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
          <span style={{ fontSize: 12, color: "var(--text-sec)", flexShrink: 0 }}>Destination:</span>
          <input
            className="field-input"
            style={{ fontFamily: "ui-monospace, Consolas, monospace", fontSize: 11.5 }}
            value={destinationRoot}
            onChange={(e) => setDestinationRoot(e.target.value)}
            placeholder="Choose a destination root folder…"
          />
          <button className="btn" onClick={pickDestination} style={{ flexShrink: 0 }}>
            <FolderOpen size={13} /> Choose Folder…
          </button>
        </div>

        <input
          className="field-input"
          style={{ fontFamily: "ui-monospace, Consolas, monospace", fontSize: 12.5 }}
          value={template}
          onChange={(e) => setTemplate(e.target.value)}
          placeholder="%albumartist%/%year% - %album%/%disc%-%track% - %title%"
        />

        <div className="chip-strip">
          {ORGANIZE_PRESETS.map((preset) => (
            <button
              key={preset}
              type="button"
              className={`preset-pill ${template === preset ? "active" : ""}`}
              onClick={() => setTemplate(preset)}
            >
              {preset}
            </button>
          ))}
        </div>

        <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", gap: 12, flexWrap: "wrap" }}>
          <div style={{ display: "flex", alignItems: "center", gap: 12 }}>
            <div className="seg-control">
              <button type="button" className={`seg-btn ${mode === "move" ? "active" : ""}`} onClick={() => setMode("move")}>
                Move
              </button>
              <button type="button" className={`seg-btn ${mode === "copy" ? "active" : ""}`} onClick={() => setMode("copy")}>
                Copy
              </button>
            </div>

            <div style={{ display: "flex", alignItems: "center", gap: 6, fontSize: 12 }}>
              <span style={{ color: "var(--text-sec)" }}>Collisions:</span>
              <select
                className="field-input"
                style={{ width: 155, padding: "4px 7px", fontSize: 11.5 }}
                value={collisionPolicy}
                onChange={(e) => setCollisionPolicy(e.target.value as CollisionPolicy)}
              >
                <option value="suffix">Add suffix (2)</option>
                <option value="skip">Skip colliding</option>
              </select>
            </div>
          </div>

          {mode === "move" && (
            <label style={{ display: "flex", alignItems: "center", gap: 6, fontSize: 12, cursor: "pointer" }}>
              <input
                type="checkbox"
                checked={removeEmptySourceFolders}
                onChange={(e) => setRemoveEmptySourceFolders(e.target.checked)}
              />
              Remove empty source folders
            </label>
          )}
        </div>

        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
          <span style={{ fontSize: 11.5, color: "var(--text-sec)" }}>Preview (old path → new path):</span>
          <span style={{ fontSize: 11.5, fontWeight: 600, color: collisionCount > 0 ? "var(--warning)" : "var(--accent)" }}>
            {actionableCount} to {mode} · {collisionCount} collisions
          </span>
        </div>

        <div className="preview-list" style={{ height: 230 }}>
          {previewItems.slice(0, 100).map((item) => {
            const color =
              item.status === "ready"
                ? "var(--success)"
                : item.status === "collisionSuffix"
                ? "var(--warning)"
                : item.status === "collisionSkip" || item.status === "invalid"
                ? "var(--danger)"
                : "var(--text-sec)";
            return (
              <div key={item.id} className="preview-row">
                <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 8 }}>
                  <span className="mono-path cell-ellipsis">{item.sourcePath}</span>
                  {item.status === "ready" && (
                    <span className="badge badge-success">{mode === "move" ? "Move" : "Copy"}</span>
                  )}
                  {item.status === "unchanged" && (
                    <span style={{ fontSize: 10, color: "var(--text-ter)" }}>Unchanged</span>
                  )}
                  {item.status === "collisionSuffix" && (
                    <span className="badge badge-warning">Collision → suffix</span>
                  )}
                  {item.status === "collisionSkip" && (
                    <span className="badge badge-danger">Collision → skip</span>
                  )}
                  {item.status === "invalid" && (
                    <span className="badge badge-danger">{item.error || "Invalid"}</span>
                  )}
                </div>
                <div style={{ display: "flex", alignItems: "center", gap: 6, marginTop: 3 }}>
                  <ArrowRight size={11} color={color} style={{ flexShrink: 0 }} />
                  <span className="mono-path cell-ellipsis" style={{ color, fontWeight: 500 }}>
                    {item.destinationPath}
                  </span>
                </div>
              </div>
            );
          })}
        </div>

        <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
          <button className="btn" onClick={onClose} disabled={isRunning}>Cancel</button>
          <button
            className="btn btn-primary"
            disabled={!canRunOrganize}
            onClick={handleRun}
          >
            {mode === "move" ? `Move ${actionableCount} Files` : `Copy ${actionableCount} Files`}
          </button>
        </div>
      </div>
    </div>
  );
}

// MARK: - 4. Export Tracklist Modal

export function ExportTracklistModal({
  tracks,
  selectedTracks,
  onNotify,
  onClose,
}: {
  tracks: TrackState[];
  selectedTracks: TrackState[];
  onNotify: (msg: string, isError?: boolean) => void;
  onClose: () => void;
}) {
  const [onlySelected, setOnlySelected] = useState(selectedTracks.length > 1);
  const [format, setFormat] = useState<TracklistExportFormat>("csv");
  const [previewText, setPreviewText] = useState("");

  const targets = useMemo(
    () => (onlySelected && selectedTracks.length > 0 ? selectedTracks : tracks),
    [onlySelected, selectedTracks, tracks]
  );

  const exportInputs = useMemo(
    () =>
      targets.map((t) => ({
        path: t.path,
        fileName: t.fileName,
        fileBaseName: t.fileBaseName,
        format: t.format,
        properties: t.properties,
        metadata: stripArtwork(t.draft),
      })),
    [targets]
  );

  useEffect(() => {
    let cancelled = false;
    const timer = window.setTimeout(() => {
      invoke<string>("render_tracklist_export", {
        tracks: exportInputs.slice(0, 50),
        format,
      })
        .then((res) => {
          if (!cancelled) setPreviewText(res);
        })
        .catch(() => {
          if (!cancelled) setPreviewText("");
        });
    }, PREVIEW_DEBOUNCE_MS);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [exportInputs, format]);

  const handleCopy = async () => {
    try {
      const full = await invoke<string>("render_tracklist_export", {
        tracks: exportInputs,
        format,
      });
      await navigator.clipboard.writeText(full);
      onNotify(`Copied ${targets.length} tracks (${format.toUpperCase()})`);
    } catch (e) {
      onNotify(String(e), true);
    }
  };

  const handleExport = async () => {
    const ext = format;
    const filterName =
      format === "csv" ? "CSV Tracklist" : format === "m3u8" ? "M3U8 Playlist" : "Text Tracklist";
    const outputPath = await saveDialog({
      title: "Export Tracklist",
      defaultPath: `tracklist.${ext}`,
      filters: [{ name: filterName, extensions: [ext] }],
    });
    if (!outputPath) return;
    try {
      const count = await invoke<number>("export_tracklist_to_file", {
        tracks: exportInputs,
        format,
        outputPath,
      });
      onNotify(`Exported ${count} tracks (${format.toUpperCase()})`);
      onClose();
    } catch (e) {
      onNotify(String(e), true);
    }
  };

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card" style={{ width: 680, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "flex-start", gap: 12 }}>
          <div>
            <div style={{ fontSize: 15.5, fontWeight: 600 }}>Export Tracklist</div>
            <div style={{ fontSize: 11.5, color: "var(--text-sec)", marginTop: 2 }}>
              Export {targets.length} tracks to CSV (RFC 4180), M3U8 playlist, or plain TXT.
            </div>
          </div>
          <ScopeToggle
            selectedCount={selectedTracks.length}
            totalCount={tracks.length}
            onlySelected={onlySelected}
            onChange={setOnlySelected}
          />
        </div>

        <div className="seg-control" style={{ width: "100%" }}>
          <button
            type="button"
            className={`seg-btn ${format === "csv" ? "active" : ""}`}
            style={{ flex: 1 }}
            onClick={() => setFormat("csv")}
          >
            CSV (RFC 4180)
          </button>
          <button
            type="button"
            className={`seg-btn ${format === "m3u8" ? "active" : ""}`}
            style={{ flex: 1 }}
            onClick={() => setFormat("m3u8")}
          >
            M3U8 Playlist (UTF-8)
          </button>
          <button
            type="button"
            className={`seg-btn ${format === "txt" ? "active" : ""}`}
            style={{ flex: 1 }}
            onClick={() => setFormat("txt")}
          >
            TXT Tracklist
          </button>
        </div>

        <div style={{ fontSize: 11.5, color: "var(--text-sec)" }}>
          {targets.length > 50 ? `Preview (first 50 of ${targets.length} tracks):` : `Preview (${targets.length} tracks):`}
        </div>

        <pre className="export-preview">{previewText}</pre>

        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center", gap: 8 }}>
          <button className="btn" disabled={targets.length === 0} onClick={handleCopy}>
            <Copy size={13} /> Copy to Clipboard
          </button>
          <div style={{ display: "flex", gap: 8 }}>
            <button className="btn" onClick={onClose}>Cancel</button>
            <button className="btn btn-primary" disabled={targets.length === 0} onClick={handleExport}>
              <Download size={13} /> Export {format.toUpperCase()}…
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
