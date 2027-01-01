import { tr } from "./i18n/i18n.ts";
import { getModifiedFields, mergeMetadata } from "./types.ts";
import type {
  AudioMetadata,
  EditableField,
  RelocatedTrack,
  RenameTrackOutcome,
  SaveTrackOutcome,
  SearchCandidate,
  TrackLookupResult,
  TrackState,
} from "./types.ts";

export type FileOperationKind = "importing" | "saving" | "organizing" | "renaming" | "savingLyrics";

/** Whether `path` lies below `folder`; Windows does not tell letter case apart */
export function isPathInside(path: string, folder: string): boolean {
  const key = (p: string) => p.replace(/\\/g, "/").replace(/\/+$/, "").toLowerCase();
  return key(path).startsWith(`${key(folder)}/`);
}

/** New location of the tracks that moved with their folder; tags and unsaved edits stay */
export function applyRelocatedTracks(tracks: TrackState[], moved: RelocatedTrack[]): TrackState[] {
  if (!moved.length) return tracks;
  const byId = new Map(moved.map((m) => [m.id, m]));
  return tracks.map((t) => {
    const to = byId.get(t.id);
    return to ? { ...t, path: to.path, parentFolder: to.parentFolder } : t;
  });
}

export interface FileOperationLock {
  current(): FileOperationKind | null;
  isBusy(): boolean;
  tryAcquire(kind: FileOperationKind): boolean;
  release(kind?: FileOperationKind): void;
}

export function createFileOperationLock(): FileOperationLock {
  let active: FileOperationKind | null = null;
  return {
    current: () => active,
    isBusy: () => active !== null,
    tryAcquire(kind: FileOperationKind): boolean {
      if (active !== null) return false;
      active = kind;
      return true;
    },
    release(kind?: FileOperationKind): void {
      if (kind === undefined || active === kind) {
        active = null;
      }
    },
  };
}

export interface QueuedImportBatch {
  paths: string[];
  explicitFolders: string[];
}

export type ImportRequestResult =
  | { kind: "started" }
  | { kind: "queued"; done: Promise<void> }
  | { kind: "rejected" };

export interface ImportQueue {
  request(paths: string[], explicitFolders?: string[]): ImportRequestResult;
  drainNext(): QueuedImportBatch | null;
  finish(): void;
  pendingCount(): number;
}

/**
 * Coordinates concurrent import requests against the shared file-operation lock.
 * - Rejects while a mutating operation (saving/organizing/renaming) is active.
 * - Queues new paths when an import is already running so rapid drops/open events are not dropped.
 */
export function createImportQueue(lock: FileOperationLock): ImportQueue {
  const pending: QueuedImportBatch[] = [];
  let waiters: Array<() => void> = [];

  return {
    request(paths: string[], explicitFolders: string[] = []): ImportRequestResult {
      if (lock.current() === "importing") {
        pending.push({ paths: [...paths], explicitFolders: [...explicitFolders] });
        const done = new Promise<void>((resolve) => {
          waiters.push(resolve);
        });
        return { kind: "queued", done };
      }
      if (!lock.tryAcquire("importing")) {
        return { kind: "rejected" };
      }
      return { kind: "started" };
    },
    drainNext(): QueuedImportBatch | null {
      if (pending.length === 0) return null;
      const mergedPaths: string[] = [];
      const mergedFolders: string[] = [];
      for (const batch of pending) {
        mergedPaths.push(...batch.paths);
        mergedFolders.push(...batch.explicitFolders);
      }
      pending.length = 0;
      return { paths: mergedPaths, explicitFolders: mergedFolders };
    },
    finish(): void {
      lock.release("importing");
      const toResolve = waiters;
      waiters = [];
      for (const resolve of toResolve) {
        resolve();
      }
    },
    pendingCount(): number {
      return pending.length;
    },
  };
}

function normalizeFolderKey(raw: string): string {
  let norm = raw.trim().replace(/\\/g, "/");
  while (norm.length > 1 && norm.endsWith("/") && !(norm.length === 3 && norm[1] === ":")) {
    norm = norm.slice(0, -1);
  }
  return norm.toLowerCase();
}

/**
 * Identifies folder roots opened by the user from explicit folder picks and
 * input paths that are strict ancestors of at least one loaded track path.
 */
export function extractOpenedFolders(
  inputPaths: string[],
  loadedTrackPaths: string[],
  explicitFolders: string[] = []
): string[] {
  const normalizedTracks = loadedTrackPaths.map(normalizeFolderKey);
  const result: string[] = [];
  const seen = new Set<string>();

  const addIfNew = (raw: string) => {
    const trimmed = raw.trim();
    if (!trimmed) return;
    const key = normalizeFolderKey(trimmed);
    if (!key || seen.has(key)) return;
    seen.add(key);
    result.push(trimmed);
  };

  for (const folder of explicitFolders) {
    addIfNew(folder);
  }

  for (const candidate of inputPaths) {
    const key = normalizeFolderKey(candidate);
    if (!key || seen.has(key)) continue;
    const prefix = key.endsWith("/") ? key : `${key}/`;
    if (normalizedTracks.some((trackKey) => trackKey.startsWith(prefix))) {
      addIfNew(candidate);
    }
  }

  return result;
}

export function mergeOpenedFolders(existing: string[], added: string[]): string[] {
  const result: string[] = [];
  const seen = new Set<string>();
  for (const folder of [...existing, ...added]) {
    const trimmed = folder.trim();
    if (!trimmed) continue;
    const key = normalizeFolderKey(trimmed);
    if (!key || seen.has(key)) continue;
    seen.add(key);
    result.push(trimmed);
  }
  return result;
}

/**
 * Applies save outcomes using the exact metadata snapshots that were written to disk.
 * Any user edits made while the async save was running remain unsaved in `draft`.
 */
export function applySaveOutcomes(
  tracks: TrackState[],
  outcomes: SaveTrackOutcome[],
  savedSnapshots: Map<string, AudioMetadata>,
  now: number
): { tracks: TrackState[]; savedCount: number; failedCount: number; remainingModifiedCount: number } {
  const map = new Map(outcomes.map((o) => [o.id, o]));
  let savedCount = 0;
  let failedCount = 0;
  let remainingModifiedCount = 0;

  const nextTracks = tracks.map((t) => {
    const out = map.get(t.id);
    let updated = t;
    if (out) {
      if (out.ok) {
        savedCount++;
        const written = savedSnapshots.get(t.id);
        updated = {
          ...t,
          original: written ? { ...written } : t.original,
          saveError: null,
          lastSavedAt: now,
        };
      } else {
        failedCount++;
        updated = { ...t, saveError: out.error ?? "Save Error" };
      }
    }
    if (getModifiedFields(updated.draft, updated.original).size > 0) {
      remainingModifiedCount++;
    }
    return updated;
  });

  return { tracks: nextTracks, savedCount, failedCount, remainingModifiedCount };
}

const ALL_TEXT_FIELDS: EditableField[] = [
  "title",
  "artist",
  "album",
  "albumArtist",
  "year",
  "genre",
  "trackNumber",
  "trackTotal",
  "discNumber",
  "discTotal",
  "bpm",
  "comment",
  "composer",
  "isrc",
  "label",
  "catalogNumber",
  "lyrics",
];

/**
 * Merges incoming lookup/consensus metadata against `initial` while preserving
 * every field that the user manually changed compared to `lastApplied`.
 */
export function mergeLookupPreservingUserEdits(
  initial: AudioMetadata,
  lastApplied: AudioMetadata,
  current: AudioMetadata,
  incoming: AudioMetadata,
  overwrite: boolean,
  includeArtwork: boolean
): { merged: AudioMetadata; nextLastApplied: AudioMetadata } {
  const proposed = mergeMetadata(initial, incoming, overwrite, includeArtwork);
  const merged: AudioMetadata = { ...current };
  const nextLastApplied: AudioMetadata = { ...lastApplied };

  for (const field of ALL_TEXT_FIELDS) {
    const currentVal = current[field] || "";
    const lastVal = lastApplied[field] || "";
    if (currentVal !== lastVal) {
      // User edited this field after lookup started: keep user's value and do not
      // update lastApplied so subsequent consensus passes still see it as user-edited.
      merged[field] = current[field];
    } else {
      merged[field] = proposed[field];
      nextLastApplied[field] = proposed[field];
    }
  }

  const currentArtHash = current.artwork?.contentHash ?? null;
  const lastArtHash = lastApplied.artwork?.contentHash ?? null;
  if (currentArtHash !== lastArtHash) {
    merged.artwork = current.artwork;
  } else {
    merged.artwork = proposed.artwork;
    nextLastApplied.artwork = proposed.artwork;
  }

  return { merged, nextLastApplied };
}

export type CloseGuardDecision = "allow" | "blockBusy" | "promptUnsaved";

export function evaluateCloseGuard(
  modifiedCount: number,
  activeFileOp: FileOperationKind | null
): CloseGuardDecision {
  if (activeFileOp !== null && activeFileOp !== "importing") {
    return "blockBusy";
  }
  if (modifiedCount > 0) return "promptUnsaved";
  return "allow";
}

export type PostSaveAction = "proceed" | "reprompt" | "blockBusy" | "abort";

export function evaluatePostSaveAction(
  saveSucceeded: boolean,
  remainingModifiedCount: number,
  activeFileOp: FileOperationKind | null
): PostSaveAction {
  if (!saveSucceeded) return "abort";
  const decision = evaluateCloseGuard(remainingModifiedCount, activeFileOp);
  if (decision === "blockBusy") return "blockBusy";
  if (decision === "promptUnsaved") return "reprompt";
  return "proceed";
}

export const PREVIEW_DEBOUNCE_MS = 180;

export function canApplyPreview(
  isPreviewStale: boolean,
  hasError: boolean,
  actionableCount: number
): boolean {
  return !isPreviewStale && !hasError && actionableCount > 0;
}

// --- Import

/** Files that are read and shown at once, so a big folder neither blocks the window nor one IPC message */
export const IMPORT_PORTION = 40;

/** Paths that are neither in the list nor repeated in `paths`. Windows ignores letter case. */
export function selectNewPaths(existing: string[], paths: string[]): string[] {
  const seen = new Set(existing.map((p) => p.toLowerCase()));
  return paths.filter((path) => {
    const key = path.toLowerCase();
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

export function importSummary(
  found: number,
  added: number,
  unreadable: number
): { text: string; isError: boolean } {
  if (found === 0) return { text: tr("No supported audio files found"), isError: true };
  if (unreadable > 0) return { text: tr("Added: %lld, could not read: %lld", added, unreadable), isError: true };
  if (added === 0) return { text: tr("These files are already in the list"), isError: false };
  return { text: tr("Added %lld tracks", added), isError: false };
}

// --- Lookups
//
// Every Auto-Tag, single search and candidate choice has its own run ID. A track remembers the
// newest one, so an answer that comes after Stop or after a newer request changes nothing.

export interface LookupMergeOptions {
  overwriteExistingTags: boolean;
  fetchArtwork: boolean;
}

export function beginTrackLookup(track: TrackState, runId: string): TrackState {
  return {
    ...track,
    status: { kind: "searching" },
    lookupRun: runId,
    lookupSnapshot: { initial: { ...track.draft }, lastApplied: { ...track.draft } },
  };
}

/** `isUpdate`: a later album-wide correction, which must not turn a match into "not found" */
export function applyLookupResult(
  track: TrackState,
  runId: string,
  result: TrackLookupResult,
  options: LookupMergeOptions,
  isUpdate = false
): TrackState {
  if (track.id !== result.trackId || track.lookupRun !== runId) return track;
  const best = result.bestCandidate;
  if (best && result.enrichedMetadata) {
    const snapshot = track.lookupSnapshot ?? { initial: track.draft, lastApplied: track.draft };
    const { merged, nextLastApplied } = mergeLookupPreservingUserEdits(
      snapshot.initial,
      snapshot.lastApplied,
      track.draft,
      result.enrichedMetadata,
      options.overwriteExistingTags,
      options.fetchArtwork
    );
    return {
      ...track,
      candidates: result.allCandidates,
      selectedCandidateId: best.id,
      status: { kind: "matched", confidence: best.score, source: best.source },
      draft: merged,
      lookupSnapshot: { initial: snapshot.initial, lastApplied: nextLastApplied },
    };
  }
  if (isUpdate) return { ...track, candidates: result.allCandidates };
  return {
    ...track,
    candidates: result.allCandidates,
    status: result.errorMessage ? { kind: "error", message: result.errorMessage } : { kind: "notFound" },
  };
}

/** Ends a run that was stopped, failed or finished: nothing may stay "Searching…" */
export function endTrackLookup(track: TrackState, runId: string): TrackState {
  if (track.lookupRun !== runId) return track;
  return {
    ...track,
    lookupRun: null,
    status: track.status.kind === "searching" ? { kind: "idle" } : track.status,
  };
}

export function beginCandidateChoice(
  track: TrackState,
  runId: string,
  candidate: SearchCandidate
): TrackState {
  return {
    ...track,
    lookupRun: runId,
    selectedCandidateId: candidate.id,
    status: { kind: "matched", confidence: candidate.score, source: candidate.source },
  };
}

/** Replaces the tags of the previous candidate; values from before the search and manual edits stay */
export function applyCandidateChoice(
  track: TrackState,
  runId: string,
  enriched: AudioMetadata
): TrackState {
  if (track.lookupRun !== runId) return track;
  const snapshot = track.lookupSnapshot ?? { initial: track.draft, lastApplied: track.draft };
  const { merged, nextLastApplied } = mergeLookupPreservingUserEdits(
    snapshot.initial,
    snapshot.lastApplied,
    track.draft,
    enriched,
    true,
    true
  );
  return {
    ...track,
    lookupRun: null,
    draft: merged,
    lookupSnapshot: { initial: snapshot.initial, lastApplied: nextLastApplied },
  };
}

/** Also forgets the search, otherwise its answer would bring the reverted values back */
export function revertTrack(track: TrackState): TrackState {
  if (getModifiedFields(track.draft, track.original).size === 0) return track;
  return {
    ...track,
    draft: { ...track.original },
    status: { kind: "idle" },
    selectedCandidateId: null,
    lookupRun: null,
    lookupSnapshot: null,
  };
}

// --- Files

export interface SaveRequest {
  id: string;
  path: string;
  metadata: AudioMetadata;
  modifiedFields: (keyof AudioMetadata)[];
}

/** The cover is sent only when it was changed; without "artwork" in the fields it stays in the file */
export function buildSaveRequest(track: TrackState): SaveRequest {
  const modified = getModifiedFields(track.draft, track.original);
  return {
    id: track.id,
    path: track.path,
    metadata: modified.has("artwork") ? track.draft : { ...track.draft, artwork: null },
    modifiedFields: [...modified],
  };
}

export function applyRenameOutcomes(
  tracks: TrackState[],
  outcomes: RenameTrackOutcome[]
): { tracks: TrackState[]; renamed: number; failed: number } {
  const byId = new Map(outcomes.map((o) => [o.id, o]));
  let renamed = 0;
  const next = tracks.map((t) => {
    const out = byId.get(t.id);
    if (!out?.ok || out.newPath === t.path) return t;
    renamed++;
    const dot = out.newFileName.lastIndexOf(".");
    return {
      ...t,
      path: out.newPath,
      fileName: out.newFileName,
      fileBaseName: dot > 0 ? out.newFileName.slice(0, dot) : out.newFileName,
    };
  });
  return { tracks: next, renamed, failed: outcomes.filter((o) => !o.ok).length };
}

// --- Track list

export interface RowRange {
  start: number;
  end: number;
}

/** Rows to render: the visible ones and `overscan` more on both sides */
export function visibleRows(
  scrollTop: number,
  viewportHeight: number,
  rowCount: number,
  rowHeight: number,
  overscan = 8
): RowRange {
  const visible = Math.ceil(viewportHeight / rowHeight) + 1;
  // After filtering the list can be shorter than the old scroll position
  const first = Math.max(0, Math.min(Math.floor(scrollTop / rowHeight), rowCount - visible));
  return {
    start: Math.max(0, first - overscan),
    end: Math.min(rowCount, first + visible + overscan),
  };
}

export function centeredScrollTop(
  index: number,
  viewportHeight: number,
  rowCount: number,
  rowHeight: number
): number {
  const max = Math.max(0, rowCount * rowHeight - viewportHeight);
  return Math.max(0, Math.min(max, index * rowHeight - (viewportHeight - rowHeight) / 2));
}
