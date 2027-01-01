export interface ArtworkPayload {
  dataUrl: string;
  mimeType: string;
  width: number;
  height: number;
  byteSize: number;
  contentHash: string;
}

export interface AudioMetadata {
  title: string;
  artist: string;
  album: string;
  albumArtist: string;
  year: string;
  genre: string;
  trackNumber: string;
  trackTotal: string;
  discNumber: string;
  discTotal: string;
  bpm: string;
  comment: string;
  composer: string;
  isrc: string;
  label: string;
  catalogNumber: string;
  lyrics: string;
  artwork: ArtworkPayload | null;
}

export interface AudioProperties {
  duration: number;
  bitrateKbps: number;
  sampleRateHz: number;
  channels: number;
  fileSizeBytes: number;
}

export interface LoadedTrack {
  id: string;
  path: string;
  fileName: string;
  fileBaseName: string;
  parentFolder: string;
  format: string;
  properties: AudioProperties;
  metadata: AudioMetadata;
}

export interface SearchCandidate {
  id: string;
  source: string;
  metadata: AudioMetadata;
  artworkUrl: string | null;
  thumbnailUrl: string | null;
  duration: number | null;
  score: number;
  releaseId: string | null;
  isCompilation: boolean;
}

export interface CoverArtOption {
  id: string;
  source: string;
  title: string;
  subtitle: string;
  thumbnailUrl: string;
  fullResUrl: string;
}

export type SearchMode = "albumFirst" | "trackByTrack";

export interface AutoTagOptions {
  searchMode: SearchMode;
  overwriteExistingTags: boolean;
  fetchArtwork: boolean;
  useItunes: boolean;
  useDeezer: boolean;
  useMusicbrainzFallback: boolean;
  useDiscogs: boolean;
  useAcoustid: boolean;
  bypassCache?: boolean;
  minimumConfidence: number;
  maxConcurrency: number;
}

export interface LookupCacheStats {
  entryCount: number;
  totalBytes: number;
}

export interface StoredCredentials {
  discogsToken: string;
  acoustidApiKey: string;
}

export interface FpcalcStatus {
  available: boolean;
  path: string | null;
}

export interface AppUpdateInfo {
  version: string;
  releaseUrl: string;
  downloadUrl: string;
  notes: string;
}

export interface UpdateCheckResult {
  status: "available" | "upToDate" | "rateLimited" | "error";
  currentVersion: string;
  update: AppUpdateInfo | null;
  message: string | null;
}

export interface TrackLookupResult {
  trackId: string;
  bestCandidate: SearchCandidate | null;
  allCandidates: SearchCandidate[];
  enrichedMetadata: AudioMetadata | null;
  errorMessage: string | null;
}

export interface SaveTrackOutcome {
  id: string;
  ok: boolean;
  error: string | null;
}

export interface RenameTrackOutcome {
  id: string;
  newPath: string;
  newFileName: string;
  ok: boolean;
  error: string | null;
}

export interface FilenameFieldChange {
  field: keyof AudioMetadata;
  fieldLabel: string;
  parsedValue: string;
  currentValue: string;
  willApply: boolean;
}

export interface FilenameParsePreviewItem {
  id: string;
  fileName: string;
  relativeDisplayPath: string;
  matched: boolean;
  changes: FilenameFieldChange[];
  hasApplicableChanges: boolean;
  resultingMetadata: AudioMetadata;
}

export type BatchTextFieldScope =
  | "allText"
  | "title"
  | "artist"
  | "album"
  | "albumArtist"
  | "genre"
  | "comment";

export type BatchTextTransform =
  | "none"
  | "titleCase"
  | "sentenceCase"
  | "uppercase"
  | "lowercase"
  | "trimCollapse"
  | "swapArtistTitle";

export interface BatchFindReplaceOptions {
  scope: BatchTextFieldScope;
  find: string;
  replace: string;
  caseSensitive: boolean;
  useRegex: boolean;
  wholeWord: boolean;
  transform: BatchTextTransform;
}

export interface BatchFieldDiff {
  field: keyof AudioMetadata;
  fieldLabel: string;
  before: string;
  after: string;
  matchCount: number;
}

export interface BatchTrackDiff {
  id: string;
  fileName: string;
  fieldDiffs: BatchFieldDiff[];
  resultingMetadata: AudioMetadata;
}

export interface BatchFindReplacePreview {
  regexError: string | null;
  totalMatches: number;
  affectedTracks: BatchTrackDiff[];
}

export type OrganizeMode = "move" | "copy";
export type CollisionPolicy = "suffix" | "skip";

export interface OrganizeTrackInput {
  id: string;
  path: string;
  fileBaseName: string;
  current: AudioMetadata;
}

export interface OrganizeRequest {
  tracks: OrganizeTrackInput[];
  destinationRoot: string;
  template: string;
  mode: OrganizeMode;
  collisionPolicy: CollisionPolicy;
  removeEmptySourceFolders: boolean;
  openedFolders: string[];
}

export interface OrganizePreviewItem {
  id: string;
  sourcePath: string;
  destinationPath: string;
  relativeDestination: string;
  status: "ready" | "unchanged" | "collisionSuffix" | "collisionSkip" | "invalid";
  error: string | null;
}

export interface OrganizeExecutionOutcome {
  id: string;
  sourcePath: string;
  destinationPath: string;
  newFileName: string;
  newFileBaseName: string;
  newParentFolder: string;
  status: string;
  ok: boolean;
  movedOrCopied: boolean;
  error: string | null;
}

export interface OrganizeExecutionSummary {
  outcomes: OrganizeExecutionOutcome[];
  succeededCount: number;
  skippedCount: number;
  failedCount: number;
  removedEmptyFolders: number;
}

export interface FolderRenameRequest {
  tracks: { id: string; path: string; current: AudioMetadata }[];
  selectedIds: string[] | null;
  template: string;
  collisionPolicy: CollisionPolicy;
  openedFolders: string[];
}

export type FolderRenameStatus =
  | "ready"
  | "unchanged"
  | "collisionSuffix"
  | "collisionSkip"
  | "protected"
  | "mixedAlbums"
  | "emptyName"
  | "missing";

export interface FolderRenamePreviewItem {
  folderPath: string;
  parentPath: string;
  oldName: string;
  newName: string;
  destinationPath: string;
  trackCount: number;
  status: FolderRenameStatus;
}

export interface FolderRenameOutcome {
  folderPath: string;
  destinationPath: string;
  oldName: string;
  status: FolderRenameStatus;
  ok: boolean;
  renamed: boolean;
  error: string | null;
}

export interface RelocatedTrack {
  id: string;
  path: string;
  parentFolder: string;
}

export interface FolderRenameSummary {
  outcomes: FolderRenameOutcome[];
  renamedCount: number;
  skippedCount: number;
  failedCount: number;
  tracks: RelocatedTrack[];
  openedFolders: string[];
}

export type TracklistExportFormat = "csv" | "m3u8" | "txt";

export type TrackStatus =
  | { kind: "idle" }
  | { kind: "searching" }
  | { kind: "matched"; confidence: number; source: string }
  | { kind: "notFound" }
  | { kind: "error"; message: string };

/** One portion of an import: every requested path is in one of the two lists */
export interface LoadedTracks {
  tracks: LoadedTrack[];
  failed: { path: string; error: string }[];
}

export interface TrackState {
  id: string;
  path: string;
  fileName: string;
  fileBaseName: string;
  parentFolder: string;
  format: string;
  properties: AudioProperties;
  original: AudioMetadata;
  draft: AudioMetadata;
  status: TrackStatus;
  candidates: SearchCandidate[];
  selectedCandidateId: string | null;
  lastSavedAt: number | null;
  saveError: string | null;
  /** Newest search or candidate choice for this track; answers of older ones are ignored */
  lookupRun?: string | null;
  lookupSnapshot?: {
    initial: AudioMetadata;
    lastApplied: AudioMetadata;
  } | null;
}

export type TrackFilter = "all" | "modified" | "missingArtwork" | "notFound";

export type EditableField = Exclude<keyof AudioMetadata, "artwork">;

export function emptyMetadata(): AudioMetadata {
  return {
    title: "",
    artist: "",
    album: "",
    albumArtist: "",
    year: "",
    genre: "",
    trackNumber: "",
    trackTotal: "",
    discNumber: "",
    discTotal: "",
    bpm: "",
    comment: "",
    composer: "",
    isrc: "",
    label: "",
    catalogNumber: "",
    lyrics: "",
    artwork: null,
  };
}

export function getModifiedFields(draft: AudioMetadata, original: AudioMetadata): Set<keyof AudioMetadata> {
  const diff = new Set<keyof AudioMetadata>();
  const textKeys: EditableField[] = [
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
  for (const k of textKeys) {
    if ((draft[k] || "") !== (original[k] || "")) diff.add(k);
  }
  const a1 = draft.artwork?.contentHash ?? null;
  const a2 = original.artwork?.contentHash ?? null;
  if (a1 !== a2) diff.add("artwork");
  return diff;
}

export function mergeMetadata(
  base: AudioMetadata,
  incoming: AudioMetadata,
  overwrite: boolean,
  includeArtwork: boolean
): AudioMetadata {
  const next: AudioMetadata = { ...base };
  const textKeys: EditableField[] = [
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
    "composer",
    "isrc",
    "label",
    "catalogNumber",
  ];
  for (const k of textKeys) {
    const val = (incoming[k] || "").trim();
    if (!val) continue;
    if (overwrite || !(base[k] || "").trim()) {
      next[k] = val;
    }
  }
  if (includeArtwork && incoming.artwork) {
    if (overwrite || !base.artwork) {
      next.artwork = incoming.artwork;
    }
  }
  return next;
}

export function formatDuration(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds <= 0) return "—:—";
  const total = Math.round(seconds);
  const m = Math.floor(total / 60);
  const s = total % 60;
  return `${m}:${String(s).padStart(2, "0")}`;
}

export function formatBytes(bytes: number): string {
  if (bytes <= 0) return "";
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(0)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export function cleanJunkText(input: string): string {
  let s = input.replace(/_/g, " ");
  const patterns = [
    /\[\s*\d{2,4}\s*k(?:bps)?\s*\]/gi,
    /\(\s*\d{2,4}\s*k(?:bps)?\s*\)/gi,
    /\[\s*(?:flac|mp3|wav|alac|aac|ogg|hq|hd|lossless|web|cd|vinyl|24bit|16bit)[^\]]*\]/gi,
    /\(\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|hq|hd|audio|video|visualizer|full\s*version)\s*\)/gi,
    /(?:https?:\/\/)?(?:www\.)?[a-z0-9-]+\.(?:net|com|ru|org|me|cc|fm|mp3|club|info)\b/gi,
    /\b(?:zaycev|mp3party|muzofond|drivemusic|hitmo|kissvk|mp3uk|sefon|lightaudio|pesni)\b/gi,
    /\(\s*\)/g,
    /\[\s*\]/g,
  ];
  for (const re of patterns) {
    s = s.replace(re, " ");
  }
  return s.replace(/\s{2,}/g, " ").replace(/^[\s\-–—_.]+|[\s\-–—_.]+$/g, "");
}

export function parseFilenameSimple(baseName: string): { trackNumber: string; artist: string; title: string } {
  let name = cleanJunkText(baseName);
  let trackNumber = "";
  const m = name.match(/^(?:(?:\d{1,2}-)?(\d{1,3}))(?:\s*[.\-)_]\s*|\s+)(.+)$/);
  if (m) {
    const n = parseInt(m[1], 10);
    if (n >= 1 && n <= 199 && m[2].trim()) {
      trackNumber = String(n);
      name = m[2].trim();
    }
  }
  for (const sep of [" - ", " – ", " — ", " _ "]) {
    const idx = name.indexOf(sep);
    if (idx > 0) {
      const left = name.slice(0, idx).trim();
      const right = name.slice(idx + sep.length).trim();
      if (left && right && Number.isNaN(Number(left))) {
        return { trackNumber, artist: left, title: right };
      }
    }
  }
  return { trackNumber, artist: "", title: name };
}

export function buildProposedFileName(track: TrackState, template: string): string {
  const num = parseInt(track.draft.trackNumber, 10);
  const padded = num > 0 ? String(num).padStart(2, "0") : "";
  let out = template
    .replaceAll("{track}", padded)
    .replaceAll("{artist}", track.draft.artist || "Unknown Artist")
    .replaceAll("{title}", track.draft.title || track.fileBaseName)
    .replaceAll("{album}", track.draft.album)
    .replaceAll("{year}", track.draft.year);
  out = out
    .replace(/^\s*[.\-\s]+/, "")
    .replace(/\s*-\s*-\s*/g, " - ")
    .replace(/[\\/:*?"<>|]/g, " ")
    .replace(/\s{2,}/g, " ")
    .trim();
  if (!out) out = track.fileBaseName;
  const dot = track.fileName.lastIndexOf(".");
  const ext = dot >= 0 ? track.fileName.slice(dot) : "";
  return `${out}${ext}`;
}
