// Tags from a Bandcamp link, the counterpart of `stageImport` in AppStore.swift
import { mergeLookupPreservingUserEdits } from "./stateLogic.ts";
import type { ArtworkPayload, AudioMetadata, SearchCandidate, TrackState } from "./types";

export interface ImportTrack {
  number: number;
  title: string;
  artist: string;
  duration: number | null;
  metadata: AudioMetadata;
}

export interface ImportRelease {
  pageUrl: string;
  album: string;
  artist: string;
  year: string;
  genre: string;
  imageUrl: string | null;
  originalImageUrl: string | null;
  tracks: ImportTrack[];
}

export interface ImportAnswer {
  release: ImportRelease;
  /** Track id to the index of its track in the release */
  matches: Record<string, number>;
}

/** A track of the release can only be given to one file; -1 gives the file none */
export function assignImport(matches: Record<string, number>, id: string, index: number): Record<string, number> {
  const next = Object.fromEntries(Object.entries(matches).filter(([file, other]) => file !== id && other !== index));
  if (index >= 0) next[id] = index;
  return next;
}

/** Puts the release into the drafts like a search result; Save writes it */
export function stageImport(
  tracks: TrackState[],
  release: ImportRelease,
  matches: Record<string, number>,
  artwork: ArtworkPayload | null,
  overwrite: boolean
): { tracks: TrackState[]; staged: number } {
  let staged = 0;
  const next = tracks.map((track) => {
    const index = matches[track.id];
    const found = index === undefined ? undefined : release.tracks[index];
    if (!found) return track;
    staged += 1;
    const metadata = { ...found.metadata, artwork };
    const snapshot = track.lookupSnapshot ?? { initial: track.draft, lastApplied: track.draft };
    const { merged, nextLastApplied } = mergeLookupPreservingUserEdits(
      snapshot.initial,
      snapshot.lastApplied,
      track.draft,
      metadata,
      overwrite,
      artwork !== null
    );
    const candidate: SearchCandidate = {
      id: `bandcamp-${release.pageUrl}-${index}`,
      source: "Bandcamp",
      metadata,
      artworkUrl: release.imageUrl,
      thumbnailUrl: release.imageUrl,
      duration: found.duration,
      score: 1,
      releaseId: null,
      isCompilation: false,
    };
    return {
      ...track,
      draft: merged,
      lookupSnapshot: { initial: snapshot.initial, lastApplied: nextLastApplied },
      // A search that is still running must not replace what the user chose here
      lookupRun: null,
      candidates: [candidate, ...track.candidates.filter((c) => c.source !== "Bandcamp")],
      selectedCandidateId: candidate.id,
      status: { kind: "matched" as const, confidence: 1, source: "Bandcamp" },
    };
  });
  return { tracks: next, staged };
}
