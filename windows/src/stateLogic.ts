import { getModifiedFields, mergeMetadata } from "./types.ts";
import type {
  AudioMetadata,
  EditableField,
  SaveTrackOutcome,
  TrackState,
} from "./types.ts";

export type FileOperationKind = "importing" | "saving" | "organizing" | "renaming";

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
        updated = { ...t, saveError: out.error ?? "Save error" };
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
  if (activeFileOp === "saving" || activeFileOp === "organizing" || activeFileOp === "renaming") {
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
