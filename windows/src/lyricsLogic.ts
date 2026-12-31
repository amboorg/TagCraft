// Logic of the Fetch Lyrics window, the counterpart of LyricsFetchModel.swift
import type { AudioMetadata, TrackState } from "./types";

export type LyricsDestination = "tags" | "sidecar" | "both";
export type LyricsPreference = "preferSynced" | "syncedOnly" | "plainOnly";
export type LyricsStatus =
  | "waiting"
  | "searching"
  | "synced"
  | "plain"
  | "instrumental"
  | "notFound"
  | "skipped"
  | "failed";

export interface LyricsCandidate {
  id: string;
  source: string;
  title: string;
  artist: string;
  album: string;
  duration: number | null;
  instrumental: boolean;
  synced: string | null;
  plain: string | null;
}

/** Payload of the "lyrics-result" event */
export interface LyricsTrackResult {
  trackId: string;
  status: LyricsStatus;
  text: string | null;
  candidates: LyricsCandidate[];
  selectedId: string | null;
  wantsTags: boolean;
  wantsSidecar: boolean;
  error: string | null;
}

export interface LyricsFileOutcome {
  id: string;
  outcome: "saved" | "skipped" | null;
  error: string | null;
}

export interface LyricsRow extends LyricsTrackResult {
  title: string;
  artist: string;
  /** Lyrics in the tags when the search started */
  existing: string;
  /** What this window already put into the tags; another choice may replace it */
  stagedText: string | null;
  sidecarSaved: boolean;
  loadedMore: boolean;
}

/** The request for one track, without its cover */
export function lyricsInput(track: TrackState) {
  return {
    id: track.id,
    path: track.path,
    fileBaseName: track.fileBaseName,
    duration: track.properties.duration,
    current: { ...track.draft, artwork: null } as AudioMetadata,
    customQuery: null,
  };
}

export function startLyricsRows(tracks: TrackState[]): LyricsRow[] {
  return tracks.map((t) => ({
    trackId: t.id,
    title: t.draft.title || t.fileBaseName,
    artist: t.draft.artist,
    existing: t.draft.lyrics,
    status: "waiting",
    text: null,
    candidates: [],
    selectedId: null,
    wantsTags: false,
    wantsSidecar: false,
    error: null,
    stagedText: null,
    sidecarSaved: false,
    loadedMore: false,
  }));
}

export function isFinished(row: LyricsRow): boolean {
  return row.status !== "waiting" && row.status !== "searching";
}

export function applyLyricsResult(rows: LyricsRow[], result: LyricsTrackResult): LyricsRow[] {
  // A late "searching" event must not hide a result
  return rows.map((r) =>
    r.trackId === result.trackId && !(result.status === "searching" && isFinished(r)) ? { ...r, ...result } : r
  );
}

/** What a version gives with the chosen format */
export function candidateResult(
  candidate: LyricsCandidate,
  preference: LyricsPreference
): { status: "synced" | "plain" | "instrumental" | "notFound"; text: string | null } {
  if (candidate.instrumental) return { status: "instrumental", text: null };
  if (candidate.synced && preference !== "plainOnly") return { status: "synced", text: candidate.synced };
  if (candidate.plain && preference !== "syncedOnly") return { status: "plain", text: candidate.plain };
  return { status: "notFound", text: null };
}

export function chooseLyrics(
  row: LyricsRow,
  candidate: LyricsCandidate,
  preference: LyricsPreference,
  overwrite: boolean
): LyricsRow {
  return {
    ...row,
    ...candidateResult(candidate, preference),
    selectedId: candidate.id,
    error: null,
    wantsTags: row.wantsTags || row.stagedText !== null,
    wantsSidecar: row.wantsSidecar || (row.sidecarSaved && overwrite),
  };
}

/** The service of the result a row shows */
export function rowSource(row: LyricsRow): string | null {
  if (!isFinished(row)) return null;
  return row.candidates.find((c) => c.id === row.selectedId)?.source ?? null;
}

export function addCandidates(row: LyricsRow, found: LyricsCandidate[]): LyricsRow {
  const known = new Set(row.candidates.map((c) => c.id));
  return { ...row, candidates: [...row.candidates, ...found.filter((c) => !known.has(c.id))], loadedMore: true };
}

/**
 * Puts lyrics into the drafts. Without `overwrite`, tracks that have lyrics by now are left alone,
 * unless this window added them itself.
 */
export function stageLyrics(
  tracks: TrackState[],
  rows: LyricsRow[],
  overwrite: boolean
): { tracks: TrackState[]; staged: number } {
  const byId = new Map(rows.filter((r) => r.wantsTags && r.text).map((r) => [r.trackId, r]));
  let staged = 0;
  const next = tracks.map((t) => {
    const row = byId.get(t.id);
    const current = t.draft.lyrics || "";
    if (!row?.text || current === row.text) return t;
    if (!overwrite && current && current !== row.stagedText) return t;
    staged += 1;
    return { ...t, draft: { ...t.draft, lyrics: row.text } };
  });
  return { tracks: next, staged };
}
