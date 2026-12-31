import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { emptyMetadata } from "../src/types.ts";
import type { TrackState } from "../src/types.ts";
import { assignImport, stageImport } from "../src/importLogic.ts";
import type { ImportRelease } from "../src/importLogic.ts";
import {
  DEFAULT_LYRICS_SOURCES,
  hasLyricsSource,
  normalizedEndpoint,
  parseLyricsSources,
  sourcesSignature,
} from "../src/lyricsSources.ts";

function track(id: string): TrackState {
  const meta = { ...emptyMetadata(), title: "Old", comment: "keep" };
  return {
    id,
    path: `C:\\Music\\${id}.mp3`,
    fileName: `${id}.mp3`,
    fileBaseName: id,
    parentFolder: "Music",
    format: "MP3",
    properties: { duration: 65, bitrateKbps: 320, sampleRateHz: 44100, channels: 2, fileSizeBytes: 1 },
    original: { ...meta },
    draft: { ...meta },
    status: { kind: "idle" },
    candidates: [],
    selectedCandidateId: null,
    lastSavedAt: null,
    saveError: null,
    lookupRun: "running",
  };
}

const release: ImportRelease = {
  pageUrl: "https://artist.bandcamp.com/album/record",
  album: "Record",
  artist: "Artist",
  year: "2011",
  genre: "Electronic",
  imageUrl: null,
  originalImageUrl: null,
  tracks: [{ number: 1, title: "Key", artist: "", duration: 65, metadata: { ...emptyMetadata(), title: "Key", album: "Record" } }],
};

describe("import from URL", () => {
  it("changes only the drafts of matched files", () => {
    const tracks = [track("a"), track("b")];
    const { tracks: next, staged } = stageImport(tracks, release, { a: 0 }, null, true);
    assert.equal(staged, 1);
    assert.deepEqual([next[0].draft.title, next[0].draft.album, next[0].draft.comment], ["Key", "Record", "keep"]);
    assert.equal(next[0].original.title, "Old");
    assert.deepEqual(next[0].status, { kind: "matched", confidence: 1, source: "Bandcamp" });
    assert.equal(next[0].lookupRun, null);
    assert.equal(next[1], tracks[1]);
    // Without overwrite only empty fields are filled
    const kept = stageImport(tracks, release, { a: 0 }, null, false).tracks[0].draft;
    assert.deepEqual([kept.title, kept.album], ["Old", "Record"]);
  });

  it("gives a track of the release to one file only", () => {
    assert.deepEqual(assignImport({ a: 0, b: 1 }, "b", 0), { b: 0 });
    assert.deepEqual(assignImport({ a: 0 }, "a", -1), {});
  });
});

describe("lyrics sources", () => {
  it("accept only http and https addresses", () => {
    assert.equal(normalizedEndpoint(" https://my.host/lrc// "), "https://my.host/lrc");
    assert.equal(normalizedEndpoint("http://192.168.1.5:3000"), "http://192.168.1.5:3000");
    for (const bad of ["", "my.host", "ftp://my.host", "https://", "https://my.host/?a=1", "https://my.host#x", "https://u:p@my.host", "https://my host"]) {
      assert.equal(normalizedEndpoint(bad), null, bad);
    }
  });

  it("survive damaged settings", () => {
    assert.deepEqual(parseLyricsSources(null), DEFAULT_LYRICS_SOURCES);
    assert.deepEqual(parseLyricsSources("{"), DEFAULT_LYRICS_SOURCES);
    assert.deepEqual(parseLyricsSources("null"), DEFAULT_LYRICS_SOURCES);
    const none = parseLyricsSources('{"useLrclib":false,"useLyricsOvh":false,"customUrl":"nonsense"}');
    assert.equal(hasLyricsSource(none), false);
    assert.equal(sourcesSignature(none), "false false false ");
    assert.equal(hasLyricsSource({ ...none, customUrl: "http://localhost:3000" }), true);
  });
});
