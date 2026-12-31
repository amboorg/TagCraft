import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { emptyMetadata, getModifiedFields, mergeMetadata } from "../src/types.ts";
import type { TrackState } from "../src/types.ts";
import { evaluateCloseGuard, mergeLookupPreservingUserEdits } from "../src/stateLogic.ts";
import {
  addCandidates,
  applyLyricsResult,
  candidateResult,
  chooseLyrics,
  lyricsInput,
  stageLyrics,
  startLyricsRows,
} from "../src/lyricsLogic.ts";
import type { LyricsCandidate, LyricsRow } from "../src/lyricsLogic.ts";

function track(id: string, lyrics = ""): TrackState {
  const meta = { ...emptyMetadata(), title: "Song", artist: "Artist", lyrics };
  return {
    id,
    path: `C:\\Music\\${id}.mp3`,
    fileName: `${id}.mp3`,
    fileBaseName: id,
    parentFolder: "Music",
    format: "MP3",
    properties: { duration: 200, bitrateKbps: 320, sampleRateHz: 44100, channels: 2, fileSizeBytes: 1 },
    original: { ...meta },
    draft: { ...meta },
    status: { kind: "idle" },
    candidates: [],
    selectedCandidateId: null,
    lastSavedAt: null,
    saveError: null,
  };
}

const candidate = (id: string, synced: string | null, plain: string | null): LyricsCandidate => ({
  id, source: "LRCLIB", title: "Song", artist: "Artist", album: "", duration: 200, instrumental: false, synced, plain,
});

const found = (t: TrackState, text: string, extra: Partial<LyricsRow> = {}): LyricsRow => ({
  ...startLyricsRows([t])[0], status: "plain", text, wantsTags: true, ...extra,
});

describe("lyrics", () => {
  it("are a change of the draft and are not touched by Auto-Tag", () => {
    const original = emptyMetadata();
    const draft = { ...original, lyrics: "Text" };
    assert.deepEqual([...getModifiedFields(draft, original)], ["lyrics"]);
    assert.equal(mergeMetadata(draft, { ...emptyMetadata(), title: "New" }, true, true).lyrics, "Text");
    // Added while the lookup was running
    const merged = mergeLookupPreservingUserEdits(original, original, draft, { ...original, title: "New" }, true, true).merged;
    assert.deepEqual([merged.title, merged.lyrics], ["New", "Text"]);
  });

  it("are staged without overwriting the user's own text", () => {
    const tracks = [track("a", "Mine"), track("b"), track("c", "From this window")];
    const rows = [found(tracks[0], "x"), found(tracks[1], "y"), found(tracks[2], "z", { stagedText: "From this window" })];
    const kept = stageLyrics(tracks, rows, false);
    assert.deepEqual(kept.tracks.map((t) => t.draft.lyrics), ["Mine", "y", "z"]);
    assert.equal(kept.staged, 2);
    assert.equal(kept.tracks[1].original.lyrics, "");
    assert.equal(kept.tracks[0], tracks[0]);
    assert.deepEqual(stageLyrics(tracks, rows, true).tracks.map((t) => t.draft.lyrics), ["x", "y", "z"]);
    assert.equal(stageLyrics(tracks, rows.map((r) => ({ ...r, wantsTags: false })), true).staged, 0);
  });

  it("use the chosen format", () => {
    const both = candidate("1", "[00:01.00]s", "p");
    assert.deepEqual(candidateResult(both, "preferSynced"), { status: "synced", text: "[00:01.00]s" });
    assert.deepEqual(candidateResult(both, "plainOnly"), { status: "plain", text: "p" });
    assert.equal(candidateResult(candidate("2", null, "p"), "syncedOnly").status, "notFound");
    assert.deepEqual(candidateResult({ ...both, instrumental: true }, "preferSynced"), { status: "instrumental", text: null });
  });

  it("can be exchanged for another version after they were added", () => {
    const row = found(track("a"), "old", { wantsTags: false, stagedText: "old", sidecarSaved: true, candidates: [candidate("1", null, "old")] });
    const more = addCandidates(row, [candidate("1", null, "old"), candidate("2", null, "new")]);
    assert.deepEqual(more.candidates.map((c) => c.id), ["1", "2"]);
    const chosen = chooseLyrics(more, more.candidates[1], "preferSynced", false);
    assert.deepEqual([chosen.text, chosen.selectedId, chosen.wantsTags, chosen.wantsSidecar], ["new", "2", true, false]);
    assert.equal(chooseLyrics(more, more.candidates[1], "preferSynced", true).wantsSidecar, true);
  });

  it("ignore a late start event and requests carry no cover", () => {
    const t = track("a");
    const rows = [found(t, "text")];
    const { title: _title, ...late } = { ...rows[0], status: "searching" as const, text: null };
    assert.equal(applyLyricsResult(rows, late)[0].text, "text");
    assert.equal(lyricsInput(t).current.artwork, null);
  });

  it("block closing the window while files are written", () => {
    assert.equal(evaluateCloseGuard(0, "savingLyrics"), "blockBusy");
    assert.equal(evaluateCloseGuard(0, "importing"), "allow");
  });
});
