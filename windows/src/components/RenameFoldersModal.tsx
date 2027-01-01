import { useEffect, useMemo, useState, type ReactNode } from "react";
import { invoke } from "@tauri-apps/api/core";
import { ArrowRight } from "lucide-react";
import { tr, trError } from "../i18n/i18n.ts";
import type {
  CollisionPolicy,
  FolderRenamePreviewItem,
  FolderRenameRequest,
  FolderRenameStatus,
  FolderRenameSummary,
  TrackState,
} from "../types.ts";
import { ScopeToggle, stripArtwork } from "./BatchToolsModals";

const PREVIEW_DEBOUNCE_MS = 180;

const FOLDER_PRESETS = [
  "%albumartist% - %album% (%year%)",
  "%year% - %album%",
  "%albumartist% - %album%",
  "[%year%] %albumartist% - %album%",
];

const STATUSES: Record<FolderRenameStatus, { label: string; badge: string; color: string }> = {
  ready: { label: "Ready", badge: "badge-success", color: "var(--success)" },
  unchanged: { label: "Unchanged", badge: "", color: "var(--text-sec)" },
  collisionSuffix: { label: "Collision → suffix", badge: "badge-warning", color: "var(--warning)" },
  collisionSkip: { label: "Collision → skip", badge: "badge-danger", color: "var(--danger)" },
  protected: { label: "Protected folder", badge: "badge-danger", color: "var(--danger)" },
  mixedAlbums: { label: "Mixed albums — skipped", badge: "badge-warning", color: "var(--warning)" },
  emptyName: { label: "Empty name — skipped", badge: "badge-danger", color: "var(--danger)" },
  missing: { label: "Folder not found", badge: "badge-danger", color: "var(--danger)" },
};

export type OrganizeTab = "files" | "folders";

export function OrganizeTabs({ tab, onChange }: { tab: OrganizeTab; onChange: (next: OrganizeTab) => void }) {
  return (
    <div className="seg-control" style={{ alignSelf: "center" }}>
      <button type="button" className={`seg-btn ${tab === "files" ? "active" : ""}`} onClick={() => onChange("files")}>
        {tr("Organize / Move to Folders")}
      </button>
      <button type="button" className={`seg-btn ${tab === "folders" ? "active" : ""}`} onClick={() => onChange("folders")}>
        {tr("Rename Folders In-Place")}
      </button>
    </div>
  );
}

export function RenameFoldersModal({
  tracks,
  selectedTracks,
  openedFolders,
  isFileOpBusy,
  tabs,
  onNotify,
  onBegin,
  onEnd,
  onBeforeRename,
  onExecuted,
  onClose,
}: {
  tracks: TrackState[];
  selectedTracks: TrackState[];
  openedFolders: string[];
  isFileOpBusy: boolean;
  tabs: ReactNode;
  onNotify: (text: string, isError?: boolean) => void;
  onBegin: () => boolean;
  onEnd: () => void;
  onBeforeRename: (folders: string[]) => void;
  onExecuted: (summary: FolderRenameSummary) => void;
  onClose: () => void;
}) {
  const [onlySelected, setOnlySelected] = useState(selectedTracks.length > 0);
  const [template, setTemplate] = useState(FOLDER_PRESETS[0]);
  const [collisionPolicy, setCollisionPolicy] = useState<CollisionPolicy>("suffix");
  const [items, setItems] = useState<FolderRenamePreviewItem[]>([]);
  const [previewed, setPreviewed] = useState<FolderRenameRequest | null>(null);
  const [isRunning, setIsRunning] = useState(false);

  const request = useMemo<FolderRenameRequest>(
    () => ({
      tracks: tracks.map((t) => ({ id: t.id, path: t.path, current: stripArtwork(t.draft) })),
      selectedIds: onlySelected && selectedTracks.length > 0 ? selectedTracks.map((t) => t.id) : null,
      template,
      collisionPolicy,
      openedFolders,
    }),
    [tracks, selectedTracks, onlySelected, template, collisionPolicy, openedFolders]
  );

  useEffect(() => {
    let cancelled = false;
    const show = (next: FolderRenamePreviewItem[]) => {
      if (cancelled) return;
      setItems(next);
      setPreviewed(request);
    };
    const timer = window.setTimeout(() => {
      invoke<FolderRenamePreviewItem[]>("preview_folder_renames", { request })
        .then(show)
        .catch(() => show([]));
    }, PREVIEW_DEBOUNCE_MS);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [request]);

  const toRename = items.filter((i) => i.status === "ready" || i.status === "collisionSuffix");
  const collisionCount = items.filter((i) => i.status === "collisionSuffix" || i.status === "collisionSkip").length;
  const canRun = previewed === request && toRename.length > 0 && !isRunning && !isFileOpBusy;

  const handleRun = async () => {
    if (!canRun || !onBegin()) return;
    setIsRunning(true);
    try {
      onBeforeRename(toRename.map((i) => i.folderPath));
      onExecuted(await invoke<FolderRenameSummary>("execute_folder_renames", { request }));
      onClose();
    } catch (e) {
      onNotify(tr("Error: %@", trError(e)), true);
    } finally {
      onEnd();
      setIsRunning(false);
    }
  };

  return (
    <div className="modal-backdrop" onClick={() => { if (!isRunning) onClose(); }}>
      <div className="modal-card" style={{ width: 780, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
        {tabs}
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "flex-start", gap: 12 }}>
          <div>
            <div style={{ fontSize: 15.5, fontWeight: 600 }}>{tr("Rename Folders In-Place")}</div>
            <div style={{ fontSize: 11.5, color: "var(--text-sec)", marginTop: 2 }}>
              {tr("Album folders get new names where they are. Cover art, cue sheets, logs and lyrics inside stay with the tracks.")}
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
          value={template}
          onChange={(e) => setTemplate(e.target.value)}
          placeholder={FOLDER_PRESETS[0]}
        />

        <div className="chip-strip">
          {FOLDER_PRESETS.map((preset) => (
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

        <div style={{ display: "flex", alignItems: "center", gap: 6, fontSize: 12 }}>
          <span style={{ color: "var(--text-sec)" }}>{tr("Collisions:")}</span>
          <select
            className="field-input"
            style={{ width: 155, padding: "4px 7px", fontSize: 11.5 }}
            value={collisionPolicy}
            onChange={(e) => setCollisionPolicy(e.target.value as CollisionPolicy)}
          >
            <option value="suffix">{tr("Add suffix (2)")}</option>
            <option value="skip">{tr("Skip colliding")}</option>
          </select>
        </div>

        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "center" }}>
          <span style={{ fontSize: 11.5, color: "var(--text-sec)" }}>{tr("Preview (old name → new name):")}</span>
          <span style={{ fontSize: 11.5, fontWeight: 600, color: collisionCount > 0 ? "var(--warning)" : "var(--accent)" }}>
            {tr("To rename: %lld · collisions: %lld", toRename.length, collisionCount)}
          </span>
        </div>

        <div className="preview-list" style={{ height: 250 }}>
          {items.map((item) => {
            const status = STATUSES[item.status];
            return (
              <div key={item.folderPath} className="preview-row" title={`${item.folderPath}\n→ ${item.destinationPath}`}>
                <div style={{ display: "flex", alignItems: "center", gap: 8 }}>
                  <span className="mono-path cell-ellipsis">{item.oldName}</span>
                  <ArrowRight size={11} color={status.color} style={{ flexShrink: 0 }} />
                  <span className="mono-path cell-ellipsis" style={{ color: status.color, fontWeight: 500 }}>
                    {item.newName}
                  </span>
                  <span
                    className={status.badge ? `badge ${status.badge}` : ""}
                    style={{ marginLeft: "auto", flexShrink: 0, fontSize: status.badge ? undefined : 10 }}
                  >
                    {tr(status.label)}
                  </span>
                </div>
                <div style={{ display: "flex", justifyContent: "space-between", gap: 8, marginTop: 3, fontSize: 10.5, color: "var(--text-ter)" }}>
                  <span className="cell-ellipsis">{item.parentPath}</span>
                  <span style={{ flexShrink: 0 }}>{tr("Tracks: %lld", item.trackCount)}</span>
                </div>
              </div>
            );
          })}
        </div>

        <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
          <button className="btn" onClick={onClose} disabled={isRunning}>{tr("Cancel")}</button>
          <button className="btn btn-primary" disabled={!canRun} onClick={handleRun}>
            {tr("Rename (%lld)", toRename.length)}
          </button>
        </div>
      </div>
    </div>
  );
}
