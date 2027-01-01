import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { emptyMetadata, getModifiedFields } from "../src/types.ts";
import type {
  ArtworkPayload,
  AudioMetadata,
  SearchCandidate,
  TrackLookupResult,
  TrackState,
} from "../src/types.ts";
import {
  applySaveOutcomes,
  applyCandidateChoice,
  applyLookupResult,
  applyRenameOutcomes,
  applyRelocatedTracks,
  isPathInside,
  beginCandidateChoice,
  beginTrackLookup,
  buildSaveRequest,
  centeredScrollTop,
  endTrackLookup,
  importSummary,
  revertTrack,
  selectNewPaths,
  visibleRows,
  canApplyPreview,
  createFileOperationLock,
  createImportQueue,
  evaluateCloseGuard,
  evaluatePostSaveAction,
  extractOpenedFolders,
  mergeLookupPreservingUserEdits,
  mergeOpenedFolders,
  PREVIEW_DEBOUNCE_MS,
} from "../src/stateLogic.ts";

function makeTrack(id: string, title: string, artist = "Artist"): TrackState {
  const meta = { ...emptyMetadata(), title, artist };
  return {
    id,
    path: `C:\\Music\\Album\\${id}.flac`,
    fileName: `${id}.flac`,
    fileBaseName: id,
    parentFolder: "Album",
    format: "FLAC",
    properties: {
      duration: 200,
      bitrateKbps: 900,
      sampleRateHz: 44100,
      channels: 2,
      fileSizeBytes: 1000,
    },
    original: { ...meta },
    draft: { ...meta },
    status: { kind: "idle" },
    candidates: [],
    selectedCandidateId: null,
    lastSavedAt: null,
    saveError: null,
  };
}

function makeArtwork(hash: string): ArtworkPayload {
  return {
    dataUrl: `data:image/jpeg;base64,${hash}`,
    mimeType: "image/jpeg",
    width: 600,
    height: 600,
    byteSize: 1234,
    contentHash: hash,
  };
}

describe("№6 extractOpenedFolders / mergeOpenedFolders", () => {
  it("keeps explicitly opened folders and folders dragged with nested files, ignoring direct files", () => {
    const folders = extractOpenedFolders(
      [
        "C:\\Music\\OpenedAlbum\\",
        "C:\\Music\\SingleTrack.flac",
        "C:\\Music\\NestedRoot",
      ],
      [
        "C:\\Music\\OpenedAlbum\\01.flac",
        "C:\\Music\\SingleTrack.flac",
        "C:\\Music\\NestedRoot\\Artist\\Album\\02.mp3",
      ],
      ["C:\\Music\\EmptyOrDuplicateFolder"]
    );

    assert.deepEqual(folders, [
      "C:\\Music\\EmptyOrDuplicateFolder",
      "C:\\Music\\OpenedAlbum\\",
      "C:\\Music\\NestedRoot",
    ]);

    const merged = mergeOpenedFolders(folders, [
      "c:/music/openedalbum",
      "C:\\Music\\SecondRoot",
    ]);
    assert.deepEqual(merged, [
      "C:\\Music\\EmptyOrDuplicateFolder",
      "C:\\Music\\OpenedAlbum\\",
      "C:\\Music\\NestedRoot",
      "C:\\Music\\SecondRoot",
    ]);
  });
});

describe("№1 applySaveOutcomes", () => {
  it("uses the written snapshot for original so edits made during Save stay modified", () => {
    const track = makeTrack("t1", "Original Title");
    // User edits title -> "Saved Title" and clicks Save
    const savedSnapshot = { ...track.draft, title: "Saved Title" };
    const savedSnapshots = new Map([[track.id, savedSnapshot]]);

    // While Save is in flight, user edits title -> "Edited During Save"
    const inFlightTrack: TrackState = {
      ...track,
      draft: { ...savedSnapshot, title: "Edited During Save" },
    };

    const res = applySaveOutcomes(
      [inFlightTrack],
      [{ id: "t1", ok: true, error: null }],
      savedSnapshots,
      123456
    );

    assert.equal(res.savedCount, 1);
    assert.equal(res.failedCount, 0);
    assert.equal(res.tracks[0].original.title, "Saved Title");
    assert.equal(res.tracks[0].draft.title, "Edited During Save");
    assert.equal(res.tracks[0].lastSavedAt, 123456);
    assert.equal(
      getModifiedFields(res.tracks[0].draft, res.tracks[0].original).has("title"),
      true,
      "Edit made during Save must remain dirty"
    );
  });

  it("clears modified state when no edits occurred during Save", () => {
    const track = makeTrack("t1", "Original");
    const savedSnapshot = { ...track.draft, title: "Updated" };
    const currentTrack: TrackState = { ...track, draft: { ...savedSnapshot } };

    const res = applySaveOutcomes(
      [currentTrack],
      [{ id: "t1", ok: true, error: null }],
      new Map([["t1", savedSnapshot]]),
      999
    );

    assert.equal(getModifiedFields(res.tracks[0].draft, res.tracks[0].original).size, 0);
  });
});

describe("№4 FileOperationLock", () => {
  it("serializes Save, Move/Organize, Rename, and Import through one shared lock", () => {
    const lock = createFileOperationLock();
    assert.equal(lock.isBusy(), false);
    assert.equal(lock.tryAcquire("saving"), true);
    assert.equal(lock.isBusy(), true);
    assert.equal(lock.current(), "saving");

    // Concurrent operations must be rejected
    assert.equal(lock.tryAcquire("organizing"), false);
    assert.equal(lock.tryAcquire("renaming"), false);
    assert.equal(lock.tryAcquire("importing"), false);
    assert.equal(lock.tryAcquire("saving"), false);

    // Releasing wrong kind does not unlock
    lock.release("organizing");
    assert.equal(lock.isBusy(), true);

    // Releasing active kind unlocks for next operation
    lock.release("saving");
    assert.equal(lock.isBusy(), false);
    assert.equal(lock.tryAcquire("organizing"), true);
    assert.equal(lock.current(), "organizing");
  });
});

describe("№14 mergeLookupPreservingUserEdits", () => {
  it("preserves user edits made after lookup started while updating untouched fields from consensus", () => {
    const initial = {
      ...emptyMetadata(),
      title: "raw title",
      artist: "raw artist",
      album: "",
      comment: "orig comment",
    };

    // Step 1: initial lookup returns single-track match
    const firstLookup = {
      ...emptyMetadata(),
      title: "Track One",
      artist: "The Band",
      album: "Single Edition",
      genre: "Rock",
      artwork: makeArtwork("art-1"),
    };
    const afterFirst = mergeLookupPreservingUserEdits(
      initial,
      initial,
      initial,
      firstLookup,
      true,
      true
    );
    assert.equal(afterFirst.merged.title, "Track One");
    assert.equal(afterFirst.merged.album, "Single Edition");
    assert.equal(afterFirst.merged.artwork?.contentHash, "art-1");

    // Step 2: before consensus arrives, user manually edits title, comment, clears genre, and sets custom artwork
    const userEdited = {
      ...afterFirst.merged,
      title: "My Custom Title",
      comment: "Vinyl Rip",
      genre: "",
      artwork: makeArtwork("user-art"),
    };

    // Step 3: consensus arrives with refined album & different title/genre/artwork
    const consensusIncoming = {
      ...emptyMetadata(),
      title: "Track One (Remastered)",
      artist: "The Band",
      album: "Studio Album (Deluxe)",
      year: "2022",
      genre: "Alternative Rock",
      artwork: makeArtwork("art-consensus"),
    };
    const afterConsensus = mergeLookupPreservingUserEdits(
      initial,
      afterFirst.nextLastApplied,
      userEdited,
      consensusIncoming,
      true,
      true
    );

    // User-edited fields must be preserved
    assert.equal(afterConsensus.merged.title, "My Custom Title");
    assert.equal(afterConsensus.merged.comment, "Vinyl Rip");
    assert.equal(afterConsensus.merged.genre, "");
    assert.equal(afterConsensus.merged.artwork?.contentHash, "user-art");

    // Untouched fields must receive consensus updates
    assert.equal(afterConsensus.merged.album, "Studio Album (Deluxe)");
    assert.equal(afterConsensus.merged.year, "2022");
    assert.equal(afterConsensus.merged.artist, "The Band");
  });
});

describe("№3 evaluateCloseGuard", () => {
  it("blocks when busy, prompts when unsaved edits exist, allows otherwise", () => {
    assert.equal(evaluateCloseGuard(0, null), "allow");
    assert.equal(evaluateCloseGuard(3, null), "promptUnsaved");
    assert.equal(evaluateCloseGuard(0, "saving"), "blockBusy");
    assert.equal(evaluateCloseGuard(2, "organizing"), "blockBusy");
    assert.equal(evaluateCloseGuard(0, "renaming"), "blockBusy");
  });

  it("Р5: does not block closing while importing (read-only)", () => {
    assert.equal(evaluateCloseGuard(0, "importing"), "allow");
    assert.equal(evaluateCloseGuard(2, "importing"), "promptUnsaved");
  });
});

describe("Р2 evaluatePostSaveAction", () => {
  it("reprompts when edits were made during Save, proceeds only when clean", () => {
    const track = makeTrack("t1", "Original");
    const savedSnapshot = { ...track.draft, title: "Saved Title" };
    const editedDuringSave: TrackState = {
      ...track,
      draft: { ...savedSnapshot, title: "Edited During Save" },
    };

    const applied = applySaveOutcomes(
      [editedDuringSave],
      [{ id: "t1", ok: true, error: null }],
      new Map([["t1", savedSnapshot]]),
      500
    );
    assert.equal(applied.remainingModifiedCount, 1);
    assert.equal(evaluatePostSaveAction(true, applied.remainingModifiedCount, null), "reprompt");
    assert.equal(evaluatePostSaveAction(false, applied.remainingModifiedCount, null), "abort");

    const secondSnapshot = { ...applied.tracks[0].draft };
    const appliedSecond = applySaveOutcomes(
      applied.tracks,
      [{ id: "t1", ok: true, error: null }],
      new Map([["t1", secondSnapshot]]),
      600
    );
    assert.equal(appliedSecond.remainingModifiedCount, 0);
    assert.equal(evaluatePostSaveAction(true, appliedSecond.remainingModifiedCount, null), "proceed");
    assert.equal(evaluatePostSaveAction(true, 0, "importing"), "proceed");
    assert.equal(evaluatePostSaveAction(true, 0, "organizing"), "blockBusy");
  });
});

describe("Р4 createImportQueue", () => {
  it("queues concurrent imports during importing and rejects during mutating ops", async () => {
    const lock = createFileOperationLock();
    const queue = createImportQueue(lock);

    // Mutating operations reject imports
    for (const op of ["saving", "organizing", "renaming"] as const) {
      assert.equal(lock.tryAcquire(op), true);
      assert.deepEqual(queue.request(["C:\\Music\\x.flac"]), { kind: "rejected" });
      assert.equal(queue.pendingCount(), 0);
      lock.release(op);
    }

    // Idle -> starts import and acquires lock
    const first = queue.request(["C:\\Music\\01.flac"]);
    assert.equal(first.kind, "started");
    assert.equal(lock.current(), "importing");

    // Concurrent imports while importing -> queued, not rejected
    const second = queue.request(["C:\\Music\\02.flac"]);
    const third = queue.request(["C:\\Music\\Album"], ["C:\\Music\\Album"]);
    assert.equal(second.kind, "queued");
    assert.equal(third.kind, "queued");
    assert.equal(queue.pendingCount(), 2);

    let secondResolved = false;
    let thirdResolved = false;
    const p2 = second.done.then(() => {
      secondResolved = true;
    });
    const p3 = third.done.then(() => {
      thirdResolved = true;
    });

    const next = queue.drainNext();
    assert.deepEqual(next, {
      paths: ["C:\\Music\\02.flac", "C:\\Music\\Album"],
      explicitFolders: ["C:\\Music\\Album"],
    });
    assert.equal(queue.drainNext(), null);
    assert.equal(secondResolved, false);

    queue.finish();
    await Promise.all([p2, p3]);
    assert.equal(secondResolved, true);
    assert.equal(thirdResolved, true);
    assert.equal(lock.current(), null);
  });
});

describe("№28 canApplyPreview / PREVIEW_DEBOUNCE_MS", () => {
  it("debounces input by 150-200ms and blocks applying stale or errored previews", () => {
    assert.ok(PREVIEW_DEBOUNCE_MS >= 150 && PREVIEW_DEBOUNCE_MS <= 200);
    assert.equal(canApplyPreview(true, false, 3), false);
    assert.equal(canApplyPreview(false, true, 3), false);
    assert.equal(canApplyPreview(false, false, 0), false);
    assert.equal(canApplyPreview(false, false, 3), true);
  });
});

const LOOKUP = { overwriteExistingTags: true, fetchArtwork: true };

function candidate(id: string, title: string): SearchCandidate {
  return {
    id,
    source: "iTunes",
    metadata: { ...emptyMetadata(), title },
    artworkUrl: null,
    thumbnailUrl: null,
    duration: null,
    score: 0.9,
    releaseId: null,
  } as unknown as SearchCandidate;
}

function lookupResult(trackId: string, fields: Partial<AudioMetadata>): TrackLookupResult {
  const best = candidate("c1", fields.title ?? "");
  return {
    trackId,
    bestCandidate: best,
    allCandidates: [best],
    enrichedMetadata: { ...emptyMetadata(), ...fields },
    errorMessage: null,
  };
}

function art(hash: string): ArtworkPayload {
  return { dataUrl: "data:,", mimeType: "image/png", width: 1, height: 1, byteSize: 1, contentHash: hash };
}

describe("Lookup runs", () => {
  it("ignores answers after Stop and after a newer request", () => {
    const first = beginTrackLookup(makeTrack("a", "Old"), "run1");
    assert.equal(first.status.kind, "searching");
    const stopped = endTrackLookup(first, "run1");
    assert.equal(stopped.status.kind, "idle", "nothing may stay on Searching");
    assert.equal(applyLookupResult(stopped, "run1", lookupResult("a", { title: "Late" }), LOOKUP), stopped);

    const second = beginTrackLookup(stopped, "run2");
    assert.equal(applyLookupResult(second, "run1", lookupResult("a", { title: "Late" }), LOOKUP), second);
    assert.equal(endTrackLookup(second, "run1"), second, "ending the old run must not stop the new one");
    const done = applyLookupResult(second, "run2", lookupResult("a", { title: "New" }), LOOKUP);
    assert.equal(done.draft.title, "New");
    assert.equal(endTrackLookup(done, "run2").status.kind, "matched");
  });

  it("keeps edits made during the search and reports notFound and errors", () => {
    let track = beginTrackLookup(makeTrack("a", "Old"), "r");
    track = { ...track, draft: { ...track.draft, artist: "Typed" } };
    const done = applyLookupResult(track, "r", lookupResult("a", { title: "New", artist: "Found" }), LOOKUP);
    assert.equal(done.draft.title, "New");
    assert.equal(done.draft.artist, "Typed");

    const empty = { ...lookupResult("a", {}), bestCandidate: null, enrichedMetadata: null };
    assert.equal(applyLookupResult(track, "r", empty, LOOKUP).status.kind, "notFound");
    assert.equal(applyLookupResult(done, "r", empty, LOOKUP, true).status.kind, "matched");
    const failed = applyLookupResult(track, "r", { ...empty, errorMessage: "x" }, LOOKUP);
    assert.deepEqual(failed.status, { kind: "error", message: "x" });
  });

  it("switches candidates from the state before the search", () => {
    let track = makeTrack("a", "Old");
    track.draft.album = "Own album";
    track = beginTrackLookup(track, "r");
    track = applyLookupResult(track, "r", lookupResult("a", { title: "One", album: "First", isrc: "X1" }), LOOKUP);
    track = { ...track, draft: { ...track.draft, genre: "Typed" } };

    const slow = beginCandidateChoice(track, "p1", candidate("c2", "Two"));
    const fast = beginCandidateChoice(slow, "p2", candidate("c3", "Three"));
    const chosen = applyCandidateChoice(fast, "p2", { ...emptyMetadata(), title: "Three", genre: "House" });
    assert.equal(chosen.draft.title, "Three");
    assert.equal(chosen.draft.album, "Own album", "the album of the previous candidate must not stay");
    assert.equal(chosen.draft.isrc, "");
    assert.equal(chosen.draft.genre, "Typed");
    const late = applyCandidateChoice(chosen, "p1", { ...emptyMetadata(), title: "Two" });
    assert.equal(late, chosen);
  });

  it("revert forgets the search, so a late answer or another candidate starts clean", () => {
    const searching = beginTrackLookup(makeTrack("a", "Old"), "r");
    const matched = applyLookupResult(searching, "r", lookupResult("a", { title: "New" }), LOOKUP);
    const reverted = revertTrack(matched);
    assert.equal(reverted.draft.title, "Old");
    assert.equal(applyLookupResult(reverted, "r", lookupResult("a", { title: "New" }), LOOKUP, true), reverted);
    const chosen = applyCandidateChoice(
      beginCandidateChoice(reverted, "p", candidate("c2", "Two")),
      "p",
      { ...emptyMetadata(), title: "Two" }
    );
    assert.equal(chosen.draft.title, "Two");
    assert.equal(revertTrack(searching), searching, "an unchanged track keeps its search");
  });
});

describe("Import, save and rename requests", () => {
  it("skips known and repeated paths and reports unreadable files", () => {
    assert.deepEqual(
      selectNewPaths(["C:\\Music\\A.mp3"], ["c:\\music\\a.MP3", "C:\\B.mp3", "C:\\b.mp3"]),
      ["C:\\B.mp3"]
    );
    assert.equal(importSummary(0, 0, 0).isError, true);
    assert.match(importSummary(3, 2, 1).text, /could not read: 1/);
    assert.match(importSummary(3, 0, 0).text, /already in the list/);
    assert.equal(importSummary(3, 3, 0).isError, false);
  });

  it("sends the cover only when it was changed", () => {
    const track = makeTrack("a", "Old");
    track.original.artwork = art("1");
    track.draft = { ...track.draft, artwork: art("1"), title: "New" };
    const textOnly = buildSaveRequest(track);
    assert.deepEqual(textOnly.modifiedFields, ["title"]);
    assert.equal(textOnly.metadata.artwork, null);
    assert.equal(textOnly.metadata.title, "New");

    track.draft.artwork = art("2");
    const withCover = buildSaveRequest(track);
    assert.ok(withCover.modifiedFields.includes("artwork"));
    assert.equal(withCover.metadata.artwork?.contentHash, "2");

    track.draft.artwork = null;
    const removed = buildSaveRequest(track);
    assert.ok(removed.modifiedFields.includes("artwork"));
    assert.equal(removed.metadata.artwork, null);
  });

  it("moves only renamed tracks and counts failures", () => {
    const tracks = [makeTrack("a", "A"), makeTrack("b", "B"), makeTrack("c", "C")];
    const { tracks: next, renamed, failed } = applyRenameOutcomes(tracks, [
      { id: "a", newPath: "C:\\Music\\Album\\1. A.flac", newFileName: "1. A.flac", ok: true, error: null },
      { id: "b", newPath: tracks[1].path, newFileName: "b.flac", ok: false, error: "in use" },
    ]);
    assert.deepEqual([renamed, failed], [1, 1]);
    assert.equal(next[0].path, "C:\\Music\\Album\\1. A.flac");
    assert.equal(next[0].fileBaseName, "1. A");
    assert.equal(next[1], tracks[1]);
    assert.equal(next[2], tracks[2]);
  });
});

describe("Track list window", () => {
  it("renders the visible part and stays valid at both ends and after filtering", () => {
    assert.deepEqual(visibleRows(0, 520, 5000, 52, 2), { start: 0, end: 13 });
    assert.deepEqual(visibleRows(52 * 1000, 520, 5000, 52, 2), { start: 998, end: 1013 });
    assert.deepEqual(visibleRows(1e9, 520, 5000, 52, 2), { start: 4987, end: 5000 });
    assert.deepEqual(visibleRows(52 * 1000, 520, 3, 52, 2), { start: 0, end: 3 });
    assert.deepEqual(visibleRows(0, 520, 0, 52, 2), { start: 0, end: 0 });
  });

  it("centers a row without leaving the list", () => {
    assert.equal(centeredScrollTop(0, 520, 5000, 52), 0);
    assert.equal(centeredScrollTop(100, 520, 5000, 52), 5200 - 234);
    assert.equal(centeredScrollTop(4999, 520, 5000, 52), 5000 * 52 - 520);
    assert.equal(centeredScrollTop(2, 520, 4, 52), 0);
  });
});

describe("folder rename", () => {
  it("finds the tracks below a folder regardless of separators and letter case", () => {
    assert.equal(isPathInside("C:\\Music\\Album\\01.flac", "c:\\music\\album"), true);
    assert.equal(isPathInside("/Music/Album/CD1/01.flac", "/Music/Album/"), true);
    assert.equal(isPathInside("/Music/Album 2/01.flac", "/Music/Album"), false);
  });

  it("moves only the relocated tracks and keeps their other state", () => {
    const tracks = ["a", "b"].map((id) => ({ id, path: `/m/old/${id}`, parentFolder: "old" }) as TrackState);
    const next = applyRelocatedTracks(tracks, [{ id: "a", path: "/m/new/a", parentFolder: "new" }]);
    assert.deepEqual(next[0], { id: "a", path: "/m/new/a", parentFolder: "new" });
    assert.equal(next[1], tracks[1]);
  });
});
