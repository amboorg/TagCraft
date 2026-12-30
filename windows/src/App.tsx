import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { convertFileSrc, invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWebview } from "@tauri-apps/api/webview";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { open as openDialog } from "@tauri-apps/plugin-dialog";
import {
  AudioWaveform,
  Check,
  CheckCircle2,
  ChevronDown,
  Download,
  ExternalLink,
  FolderInput,
  FolderOpen,
  ImagePlus,
  ListOrdered,
  Loader2,
  Music2,
  PanelRight,
  Pause,
  Pencil,
  Play,
  Plus,
  RefreshCw,
  Replace,
  RotateCcw,
  Search,
  SlidersHorizontal,
  Sparkles,
  Square,
  Tag,
  Trash2,
  Volume2,
  Wand2,
  Wrench,
  X,
} from "lucide-react";
import {
  AppUpdateInfo,
  ArtworkPayload,
  AudioMetadata,
  AutoTagOptions,
  buildProposedFileName,
  cleanJunkText,
  CoverArtOption,
  EditableField,
  formatBytes,
  formatDuration,
  FpcalcStatus,
  getModifiedFields,
  LoadedTrack,
  mergeMetadata,
  OrganizeExecutionSummary,
  OrganizeMode,
  RenameTrackOutcome,
  SaveTrackOutcome,
  SearchCandidate,
  SearchMode,
  StoredCredentials,
  TrackFilter,
  TrackLookupResult,
  TrackState,
  UpdateCheckResult,
} from "./types";
import {
  applySaveOutcomes,
  createFileOperationLock,
  createImportQueue,
  evaluateCloseGuard,
  evaluatePostSaveAction,
  extractOpenedFolders,
  FileOperationKind,
  mergeLookupPreservingUserEdits,
  mergeOpenedFolders,
  QueuedImportBatch,
} from "./stateLogic";
import appIconUrl from "./assets/app-icon.png";
import { WaveformPlayerBar } from "./components/WaveformPlayerBar";
import {
  ExportTracklistModal,
  FilenameToTagsModal,
  FindReplaceModal,
  OrganizeFilesModal,
} from "./components/BatchToolsModals";

const FORMATS = ["MP3", "FLAC", "M4A", "ALAC", "WAV", "AIFF", "OGG", "OPUS"];
const AUTO_UPDATE_KEY = "tagcraft_auto_check_updates";
const LAST_UPDATE_CHECK_KEY = "tagcraft_last_update_check";

const DEFAULT_OPTIONS: AutoTagOptions = {
  searchMode: "albumFirst",
  overwriteExistingTags: true,
  fetchArtwork: true,
  useItunes: true,
  useDeezer: true,
  useMusicbrainzFallback: true,
  useDiscogs: false,
  useAcoustid: false,
  bypassCache: false,
  minimumConfidence: 0.48,
  maxConcurrency: 10,
};

const DEFAULT_ACCENT_HEX = "#0A84FF";
const ACCENT_PRESETS = [
  { name: "Blue", hex: "#0A84FF" },
  { name: "Indigo", hex: "#5E5CE6" },
  { name: "Purple", hex: "#AF52DE" },
  { name: "Pink", hex: "#FF375F" },
  { name: "Orange", hex: "#FF9F0A" },
  { name: "Green", hex: "#30D158" },
  { name: "Teal", hex: "#32ADE6" },
];

function parseHexRgb(hex: string): [number, number, number] | null {
  const clean = hex.trim().replace(/^#/, "");
  if (!/^[0-9a-fA-F]{6}$/.test(clean)) return null;
  return [
    parseInt(clean.slice(0, 2), 16),
    parseInt(clean.slice(2, 4), 16),
    parseInt(clean.slice(4, 6), 16),
  ];
}

function adjustHexBrightness(hex: string, delta: number): string {
  const rgb = parseHexRgb(hex);
  if (!rgb) return hex;
  const clamp = (n: number) => Math.max(0, Math.min(255, Math.round(n + delta)));
  return (
    "#" +
    [clamp(rgb[0]), clamp(rgb[1]), clamp(rgb[2])]
      .map((v) => v.toString(16).padStart(2, "0"))
      .join("")
  );
}

export default function App() {
  const [tracks, setTracks] = useState<TrackState[]>([]);
  const [selectedIds, setSelectedIds] = useState<Set<string>>(new Set());
  const [lastClickedId, setLastClickedId] = useState<string | null>(null);
  const [searchQuery, setSearchQuery] = useState("");
  const [activeFilter, setActiveFilter] = useState<TrackFilter>("all");
  const [options, setOptions] = useState<AutoTagOptions>(DEFAULT_OPTIONS);

  const [isAutoTagging, setIsAutoTagging] = useState(false);
  const [progress, setProgress] = useState({ done: 0, total: 0, found: 0 });
  const fileOpLockRef = useRef(createFileOperationLock());
  const importQueueRef = useRef(createImportQueue(fileOpLockRef.current));
  const [activeFileOp, setActiveFileOp] = useState<FileOperationKind | null>(null);
  const isFileOpBusy = activeFileOp !== null;
  const isImporting = activeFileOp === "importing";
  const isSaving = activeFileOp === "saving";
  const [openedFolders, setOpenedFolders] = useState<string[]>([]);
  const [unsavedPrompt, setUnsavedPrompt] = useState<{ action: "close" | "clear"; count: number } | null>(null);
  const [promptSaving, setPromptSaving] = useState(false);
  const [isDragOver, setIsDragOver] = useState(false);
  const [showInspector, setShowInspector] = useState(true);
  const [showToolsMenu, setShowToolsMenu] = useState(false);
  const [showSettings, setShowSettings] = useState(false);
  const [showAccentPicker, setShowAccentPicker] = useState(false);
  const [accentHex, setAccentHex] = useState<string>(() => {
    try {
      const saved = localStorage.getItem("tagcraft.ui.accentHex");
      if (saved && parseHexRgb(saved)) return saved;
    } catch {
      // ignore storage errors
    }
    return DEFAULT_ACCENT_HEX;
  });
  const [showAllCandidates, setShowAllCandidates] = useState(false);
  const [toast, setToast] = useState<{ text: string; isError?: boolean } | null>(null);

  // Credentials, fpcalc status & lightweight update checker
  const [discogsToken, setDiscogsToken] = useState("");
  const [acoustidApiKey, setAcoustidApiKey] = useState("");
  const [fpcalcStatus, setFpcalcStatus] = useState<FpcalcStatus>({ available: false, path: null });
  const [testingDiscogs, setTestingDiscogs] = useState(false);
  const [discogsTestMsg, setDiscogsTestMsg] = useState<{ ok: boolean; text: string } | null>(null);
  const [autoCheckUpdates, setAutoCheckUpdates] = useState<boolean>(() => {
    const saved = localStorage.getItem(AUTO_UPDATE_KEY);
    return saved === null ? true : saved === "true";
  });
  const [checkingUpdates, setCheckingUpdates] = useState(false);
  const [availableUpdate, setAvailableUpdate] = useState<AppUpdateInfo | null>(null);
  const [currentVersion, setCurrentVersion] = useState("1.1.0");

  // Modals
  const [showCoverModal, setShowCoverModal] = useState(false);
  const [showFilenameModal, setShowFilenameModal] = useState(false);
  const [showFindReplaceModal, setShowFindReplaceModal] = useState(false);
  const [showOrganizeModal, setShowOrganizeModal] = useState(false);
  const [showExportModal, setShowExportModal] = useState(false);
  const [showRenameModal, setShowRenameModal] = useState(false);
  const [customQueryModal, setCustomQueryModal] = useState<{ id: string; query: string } | null>(null);

  // Cover gallery state
  const [coverQuery, setCoverQuery] = useState("");
  const [coverResults, setCoverResults] = useState<CoverArtOption[]>([]);
  const [coverLoading, setCoverLoading] = useState(false);

  // Rename files state
  const [renameTemplate, setRenameTemplate] = useState("{track} - {artist} - {title}");
  const [renameOnlySelected, setRenameOnlySelected] = useState(false);

  // Audio preview player
  const audioRef = useRef<HTMLAudioElement | null>(null);
  const pendingSeekRef = useRef<number | null>(null);
  const [playingId, setPlayingId] = useState<string | null>(null);
  const [isPlaying, setIsPlaying] = useState(false);
  const [currentTime, setCurrentTime] = useState(0);
  const [duration, setDuration] = useState(0);
  const [volume, setVolume] = useState<number>(() => {
    try {
      const saved = localStorage.getItem("tagcraft.player.volume");
      if (saved !== null) {
        const parsed = Number(saved);
        if (Number.isFinite(parsed)) return Math.min(1, Math.max(0, parsed));
      }
    } catch {
      // ignore storage errors
    }
    return 0.85;
  });
  const [isMuted, setIsMuted] = useState<boolean>(() => {
    try {
      return localStorage.getItem("tagcraft.player.muted") === "true";
    } catch {
      return false;
    }
  });
  const [highlightedTrackId, setHighlightedTrackId] = useState<string | null>(null);
  const highlightTimerRef = useRef<number | null>(null);
  const listScrollRef = useRef<HTMLDivElement | null>(null);

  const toastTimer = useRef<number | null>(null);
  const optionsRef = useRef(options);
  optionsRef.current = options;
  const tracksRef = useRef(tracks);
  tracksRef.current = tracks;
  const modifiedCountRef = useRef(0);

  const tryBeginFileOp = useCallback((kind: FileOperationKind): boolean => {
    if (!fileOpLockRef.current.tryAcquire(kind)) return false;
    setActiveFileOp(kind);
    return true;
  }, []);

  const endFileOp = useCallback((kind?: FileOperationKind) => {
    fileOpLockRef.current.release(kind);
    setActiveFileOp(fileOpLockRef.current.current());
  }, []);

  const notify = useCallback((text: string, isError = false) => {
    if (toastTimer.current) window.clearTimeout(toastTimer.current);
    setToast({ text, isError });
    toastTimer.current = window.setTimeout(() => setToast(null), 3600);
  }, []);

  const refreshFpcalcStatus = useCallback(async () => {
    try {
      const st = await invoke<FpcalcStatus>("check_fpcalc_status");
      setFpcalcStatus(st);
      return st;
    } catch {
      return { available: false, path: null };
    }
  }, []);

  const persistCredentials = useCallback(async (nextDiscogs: string, nextAcoustid: string) => {
    try {
      await invoke("save_credentials", {
        creds: { discogsToken: nextDiscogs, acoustidApiKey: nextAcoustid },
      });
    } catch {
      // Non-fatal
    }
  }, []);

  const testDiscogs = useCallback(async () => {
    if (!discogsToken.trim() || testingDiscogs) return;
    setTestingDiscogs(true);
    setDiscogsTestMsg(null);
    try {
      const username = await invoke<string>("test_discogs_token", { token: discogsToken });
      setDiscogsTestMsg({ ok: true, text: `Connected as ${username}` });
    } catch (e) {
      setDiscogsTestMsg({ ok: false, text: String(e) });
    } finally {
      setTestingDiscogs(false);
    }
  }, [discogsToken, testingDiscogs]);

  const checkForUpdates = useCallback(
    async (userInitiated: boolean) => {
      if (checkingUpdates) return;
      if (!userInitiated) {
        if (!autoCheckUpdates) return;
        const last = Number(localStorage.getItem(LAST_UPDATE_CHECK_KEY) || "0");
        if (last > 0 && Date.now() - last < 24 * 60 * 60 * 1000) return;
      }
      setCheckingUpdates(true);
      try {
        const res = await invoke<UpdateCheckResult>("check_for_updates");
        if (res.currentVersion) setCurrentVersion(res.currentVersion);
        if (res.status === "available" && res.update) {
          localStorage.setItem(LAST_UPDATE_CHECK_KEY, String(Date.now()));
          setAvailableUpdate(res.update);
        } else if (res.status === "upToDate") {
          localStorage.setItem(LAST_UPDATE_CHECK_KEY, String(Date.now()));
          if (userInitiated) {
            notify(res.message || `TagCraft ${res.currentVersion} is up to date`);
          }
        } else if (userInitiated) {
          notify(res.message || "Could not check for updates", true);
        }
      } catch {
        if (userInitiated) notify("Could not reach GitHub Releases", true);
      } finally {
        setCheckingUpdates(false);
      }
    },
    [autoCheckUpdates, checkingUpdates, notify]
  );

  // Initial load of saved credentials, fpcalc status & silent update check
  useEffect(() => {
    (async () => {
      try {
        const creds = await invoke<StoredCredentials>("get_credentials");
        setDiscogsToken(creds.discogsToken || "");
        setAcoustidApiKey(creds.acoustidApiKey || "");
        const fp = await refreshFpcalcStatus();
        setOptions((prev) => ({
          ...prev,
          useDiscogs: Boolean(creds.discogsToken),
          useAcoustid: Boolean(creds.acoustidApiKey) && fp.available,
        }));
      } catch {
        // Ignore on startup
      }
      checkForUpdates(false);
    })();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // Derived counters
  const modifiedCount = useMemo(
    () => tracks.filter((t) => getModifiedFields(t.draft, t.original).size > 0).length,
    [tracks]
  );
  modifiedCountRef.current = modifiedCount;
  const missingArtCount = useMemo(() => tracks.filter((t) => !t.draft.artwork).length, [tracks]);
  const notFoundCount = useMemo(() => tracks.filter((t) => t.status.kind === "notFound").length, [tracks]);

  const filteredTracks = useMemo(() => {
    const q = searchQuery.trim().toLowerCase();
    return tracks.filter((t) => {
      if (activeFilter === "modified" && getModifiedFields(t.draft, t.original).size === 0) return false;
      if (activeFilter === "missingArtwork" && t.draft.artwork) return false;
      if (activeFilter === "notFound" && t.status.kind !== "notFound") return false;
      if (!q) return true;
      return (
        t.draft.title.toLowerCase().includes(q) ||
        t.draft.artist.toLowerCase().includes(q) ||
        t.draft.album.toLowerCase().includes(q) ||
        t.draft.genre.toLowerCase().includes(q) ||
        t.fileName.toLowerCase().includes(q)
      );
    });
  }, [tracks, searchQuery, activeFilter]);

  const selectedTracks = useMemo(() => tracks.filter((t) => selectedIds.has(t.id)), [tracks, selectedIds]);
  const singleSelected = selectedTracks.length === 1 ? selectedTracks[0] : null;
  const playingTrack = useMemo(
    () => tracks.find((t) => t.id === playingId) ?? singleSelected ?? tracks[0] ?? null,
    [tracks, playingId, singleSelected]
  );

  // Import helper
  const importPaths = useCallback(
    async (paths: string[], explicitFolders: string[] = []) => {
      if (!paths.length) return;
      const req = importQueueRef.current.request(paths, explicitFolders);
      if (req.kind === "rejected") {
        notify("Another file operation is already in progress", true);
        return;
      }
      if (req.kind === "queued") {
        await req.done;
        return;
      }
      setActiveFileOp("importing");
      try {
        let batch: QueuedImportBatch | null = { paths, explicitFolders };
        while (batch) {
          try {
            const loaded = await invoke<LoadedTrack[]>("import_paths", { paths: batch.paths });
            const detectedFolders = extractOpenedFolders(
              batch.paths,
              loaded.map((item) => item.path),
              batch.explicitFolders
            );
            if (detectedFolders.length > 0) {
              setOpenedFolders((prev) => mergeOpenedFolders(prev, detectedFolders));
            }
            if (!loaded.length) {
              notify("No supported audio files found", true);
            } else {
              setTracks((prev) => {
                const existing = new Set(prev.map((t) => t.path.toLowerCase()));
                const fresh: TrackState[] = loaded
                  .filter((item) => !existing.has(item.path.toLowerCase()))
                  .map((item) => ({
                    id: item.id,
                    path: item.path,
                    fileName: item.fileName,
                    fileBaseName: item.fileBaseName,
                    parentFolder: item.parentFolder,
                    format: item.format,
                    properties: item.properties,
                    original: item.metadata,
                    draft: { ...item.metadata },
                    status: { kind: "idle" },
                    candidates: [],
                    selectedCandidateId: null,
                    lastSavedAt: null,
                    saveError: null,
                  }));
                if (fresh.length === 0) {
                  notify("These files are already in the list");
                  return prev;
                }
                if (prev.length === 0) {
                  setSelectedIds(new Set([fresh[0].id]));
                  setLastClickedId(fresh[0].id);
                }
                notify(`Added tracks: ${fresh.length}`);
                return [...prev, ...fresh];
              });
            }
          } catch (e) {
            notify(`Load error: ${String(e)}`, true);
          }
          batch = importQueueRef.current.drainNext();
        }
      } finally {
        importQueueRef.current.finish();
        setActiveFileOp(fileOpLockRef.current.current());
      }
    },
    [notify]
  );

  // File & Folder Open Dialogs
  const pickFiles = useCallback(async () => {
    if (fileOpLockRef.current.isBusy()) return;
    const res = await openDialog({
      multiple: true,
      directory: false,
      title: "Select audio files",
      filters: [
        {
          name: "Audio",
          extensions: ["mp3", "flac", "m4a", "mp4", "m4b", "alac", "wav", "wave", "aif", "aiff", "aifc", "ogg", "oga", "opus"],
        },
      ],
    });
    if (typeof res === "string") await importPaths([res]);
    else if (Array.isArray(res) && res.length) await importPaths(res);
  }, [importPaths]);

  const pickFolder = useCallback(async () => {
    if (fileOpLockRef.current.isBusy()) return;
    const res = await openDialog({
      multiple: false,
      directory: true,
      title: "Select music folder",
    });
    if (typeof res === "string") await importPaths([res], [res]);
  }, [importPaths]);

  const pickArtworkFile = useCallback(
    async (targetIds: Set<string>) => {
      const res = await openDialog({
        multiple: false,
        directory: false,
        title: "Select cover art",
        filters: [{ name: "Images", extensions: ["jpg", "jpeg", "png", "webp"] }],
      });
      if (typeof res !== "string") return;
      try {
        const art = await invoke<ArtworkPayload>("load_artwork_file", { path: res });
        setTracks((prev) =>
          prev.map((t) => (targetIds.has(t.id) ? { ...t, draft: { ...t.draft, artwork: art } } : t))
        );
        notify(`Cover art applied (${art.width}×${art.height})`);
      } catch (e) {
        notify(String(e), true);
      }
    },
    [notify]
  );

  // Listen for native Tauri drag-drop + batch lookup events
  useEffect(() => {
    const unlistenDrop = getCurrentWebview().onDragDropEvent((event) => {
      if (event.payload.type === "over" || event.payload.type === "enter") {
        setIsDragOver(true);
      } else if (event.payload.type === "leave") {
        setIsDragOver(false);
      } else if (event.payload.type === "drop") {
        setIsDragOver(false);
        const paths = event.payload.paths;
        if (paths && paths.length > 0) {
          importPaths(paths);
        }
      }
    });

    const unlistenStart = listen<string>("lookup-start", (ev) => {
      const id = ev.payload;
      setTracks((prev) => prev.map((t) => (t.id === id ? { ...t, status: { kind: "searching" } } : t)));
    });

    const unlistenComplete = listen<TrackLookupResult>("lookup-complete", (ev) => {
      const res = ev.payload;
      const opts = optionsRef.current;
      setProgress((p) => ({
        done: p.done + 1,
        total: p.total,
        found: p.found + (res.bestCandidate ? 1 : 0),
      }));
      setTracks((prev) =>
        prev.map((t) => {
          if (t.id !== res.trackId) return t;
          if (res.bestCandidate && res.enrichedMetadata) {
            const snap = t.lookupSnapshot;
            const mergedResult = snap
              ? mergeLookupPreservingUserEdits(
                  snap.initial,
                  snap.lastApplied,
                  t.draft,
                  res.enrichedMetadata,
                  opts.overwriteExistingTags,
                  opts.fetchArtwork
                )
              : null;
            return {
              ...t,
              candidates: res.allCandidates,
              selectedCandidateId: res.bestCandidate.id,
              status: {
                kind: "matched",
                confidence: res.bestCandidate.score,
                source: res.bestCandidate.source,
              },
              draft: mergedResult
                ? mergedResult.merged
                : mergeMetadata(t.draft, res.enrichedMetadata, opts.overwriteExistingTags, opts.fetchArtwork),
              lookupSnapshot:
                snap && mergedResult
                  ? { initial: snap.initial, lastApplied: mergedResult.nextLastApplied }
                  : t.lookupSnapshot,
            };
          }
          if (res.errorMessage) {
            return { ...t, candidates: res.allCandidates, status: { kind: "error", message: res.errorMessage } };
          }
          return { ...t, candidates: res.allCandidates, status: { kind: "notFound" } };
        })
      );
    });

    const unlistenConsensus = listen<TrackLookupResult>("lookup-consensus-update", (ev) => {
      const res = ev.payload;
      const opts = optionsRef.current;
      setTracks((prev) => {
        let newlyMatched = false;
        const next = prev.map((t) => {
          if (t.id !== res.trackId) return t;
          if (res.bestCandidate && res.enrichedMetadata) {
            if (t.status.kind !== "matched") {
              newlyMatched = true;
            }
            const snap = t.lookupSnapshot;
            const mergedResult = snap
              ? mergeLookupPreservingUserEdits(
                  snap.initial,
                  snap.lastApplied,
                  t.draft,
                  res.enrichedMetadata,
                  opts.overwriteExistingTags,
                  opts.fetchArtwork
                )
              : null;
            return {
              ...t,
              candidates: res.allCandidates,
              selectedCandidateId: res.bestCandidate.id,
              status: {
                kind: "matched" as const,
                confidence: res.bestCandidate.score,
                source: res.bestCandidate.source,
              },
              draft: mergedResult
                ? mergedResult.merged
                : mergeMetadata(t.draft, res.enrichedMetadata, opts.overwriteExistingTags, opts.fetchArtwork),
              lookupSnapshot:
                snap && mergedResult
                  ? { initial: snap.initial, lastApplied: mergedResult.nextLastApplied }
                  : t.lookupSnapshot,
            };
          }
          return { ...t, candidates: res.allCandidates };
        });
        if (newlyMatched) {
          setProgress((p) => ({ ...p, found: p.found + 1 }));
        }
        return next;
      });
    });

    const unlistenFinished = listen<boolean>("lookup-finished", (ev) => {
      setIsAutoTagging(false);
      setProgress((p) => {
        if (ev.payload) {
          notify("Search stopped");
        } else if (p.total > 0) {
          notify(`Found ${p.found} of ${p.total} tracks`);
        }
        return p;
      });
    });

    const unlistenClose = getCurrentWindow().onCloseRequested((event) => {
      const decision = evaluateCloseGuard(modifiedCountRef.current, fileOpLockRef.current.current());
      if (decision === "blockBusy") {
        event.preventDefault();
        notify("Wait for the current file operation to finish before closing", true);
      } else if (decision === "promptUnsaved") {
        event.preventDefault();
        setUnsavedPrompt({ action: "close", count: modifiedCountRef.current });
      }
    });

    return () => {
      unlistenDrop.then((fn) => fn());
      unlistenStart.then((fn) => fn());
      unlistenComplete.then((fn) => fn());
      unlistenConsensus.then((fn) => fn());
      unlistenFinished.then((fn) => fn());
      unlistenClose.then((fn) => fn());
    };
  }, [importPaths, notify]);

  // Batch Auto-Tag
  const startAutoTag = useCallback(
    async (onlySelected = false) => {
      const targets = onlySelected && selectedIds.size > 0 ? selectedTracks : tracks;
      if (!targets.length) return;
      setIsAutoTagging(true);
      setProgress({ done: 0, total: targets.length, found: 0 });
      const targetIdSet = new Set(targets.map((t) => t.id));
      setTracks((prev) =>
        prev.map((t) =>
          targetIdSet.has(t.id)
            ? { ...t, lookupSnapshot: { initial: { ...t.draft }, lastApplied: { ...t.draft } } }
            : t
        )
      );
      const inputs = targets.map((t) => ({
        id: t.id,
        path: t.path,
        fileBaseName: t.fileBaseName,
        duration: t.properties.duration,
        current: t.draft,
        customQuery: null,
      }));
      try {
        await invoke("lookup_batch_tracks", { inputs, options });
      } catch (e) {
        setIsAutoTagging(false);
        notify(`Search error: ${String(e)}`, true);
      }
    },
    [selectedIds, selectedTracks, tracks, options, notify]
  );

  const stopAutoTag = useCallback(async () => {
    await invoke("cancel_batch_lookup");
  }, []);

  const lookupSingle = useCallback(
    async (trackId: string, customQuery: string | null = null) => {
      const target = tracks.find((t) => t.id === trackId);
      if (!target) return;
      setTracks((prev) => prev.map((t) => (t.id === trackId ? { ...t, status: { kind: "searching" } } : t)));
      try {
        const res = await invoke<TrackLookupResult>("lookup_single_track", {
          input: {
            id: target.id,
            path: target.path,
            fileBaseName: target.fileBaseName,
            duration: target.properties.duration,
            current: target.draft,
            customQuery,
          },
          options,
        });
        setTracks((prev) =>
          prev.map((t) => {
            if (t.id !== trackId) return t;
            if (res.bestCandidate && res.enrichedMetadata) {
              notify("Tags and cover art updated");
              return {
                ...t,
                candidates: res.allCandidates,
                selectedCandidateId: res.bestCandidate.id,
                status: {
                  kind: "matched",
                  confidence: res.bestCandidate.score,
                  source: res.bestCandidate.source,
                },
                draft: mergeMetadata(t.draft, res.enrichedMetadata, options.overwriteExistingTags, options.fetchArtwork),
              };
            }
            notify("No matches found — try refining the query", true);
            return { ...t, candidates: res.allCandidates, status: { kind: "notFound" } };
          })
        );
      } catch (e) {
        notify(String(e), true);
      }
    },
    [tracks, options, notify]
  );

  const lookupFingerprint = useCallback(
    async (trackId: string) => {
      const target = tracks.find((t) => t.id === trackId);
      if (!target) return;
      setTracks((prev) => prev.map((t) => (t.id === trackId ? { ...t, status: { kind: "searching" } } : t)));
      try {
        const res = await invoke<TrackLookupResult>("lookup_fingerprint_track", {
          input: {
            id: target.id,
            path: target.path,
            fileBaseName: target.fileBaseName,
            duration: target.properties.duration,
            current: target.draft,
            customQuery: null,
          },
          options,
        });
        setTracks((prev) =>
          prev.map((t) => {
            if (t.id !== trackId) return t;
            if (res.bestCandidate && res.enrichedMetadata) {
              notify("Fingerprint match applied");
              return {
                ...t,
                candidates: res.allCandidates,
                selectedCandidateId: res.bestCandidate.id,
                status: {
                  kind: "matched",
                  confidence: res.bestCandidate.score,
                  source: res.bestCandidate.source,
                },
                draft: mergeMetadata(t.draft, res.enrichedMetadata, options.overwriteExistingTags, options.fetchArtwork),
              };
            }
            if (res.errorMessage) {
              notify(res.errorMessage, true);
              return { ...t, candidates: res.allCandidates, status: { kind: "error", message: res.errorMessage } };
            }
            notify("No AcoustID fingerprint match found", true);
            return { ...t, candidates: res.allCandidates, status: { kind: "notFound" } };
          })
        );
      } catch (e) {
        notify(String(e), true);
      }
    },
    [tracks, options, notify]
  );

  const pickCandidate = useCallback(async (track: TrackState, cand: SearchCandidate) => {
    setTracks((prev) =>
      prev.map((t) =>
        t.id === track.id
          ? {
              ...t,
              selectedCandidateId: cand.id,
              status: { kind: "matched", confidence: cand.score, source: cand.source },
            }
          : t
      )
    );
    const enriched = await invoke<AudioMetadata>("enrich_candidate", {
      candidate: cand,
      allCandidates: track.candidates,
      fetchArtwork: true,
    });
    setTracks((prev) =>
      prev.map((t) =>
        t.id === track.id ? { ...t, draft: mergeMetadata(t.draft, enriched, true, true) } : t
      )
    );
  }, []);

  // Save all modified tracks
  const saveAll = useCallback(async (): Promise<{ ok: boolean; remainingModified: number }> => {
    const currentTracks = tracksRef.current;
    const dirty = currentTracks.filter((t) => getModifiedFields(t.draft, t.original).size > 0);
    if (!dirty.length) {
      notify("No unsaved changes");
      return { ok: true, remainingModified: 0 };
    }
    if (!tryBeginFileOp("saving")) {
      notify("Another file operation is already in progress", true);
      return { ok: false, remainingModified: modifiedCountRef.current };
    }
    if (playingId && dirty.some((d) => d.id === playingId)) {
      audioRef.current?.pause();
      setIsPlaying(false);
    }
    const savedSnapshots = new Map<string, AudioMetadata>(
      dirty.map((t) => [t.id, { ...t.draft }])
    );
    try {
      const outcomes = await invoke<SaveTrackOutcome[]>("save_tracks", {
        inputs: dirty.map((t) => ({
          id: t.id,
          path: t.path,
          metadata: savedSnapshots.get(t.id) ?? t.draft,
          modifiedFields: [...getModifiedFields(t.draft, t.original)],
        })),
      });
      const now = Date.now();
      const saved = outcomes.filter((o) => o.ok).length;
      const failed = outcomes.length - saved;
      const applied = applySaveOutcomes(tracksRef.current, outcomes, savedSnapshots, now);
      tracksRef.current = applied.tracks;
      modifiedCountRef.current = applied.remainingModifiedCount;
      setTracks((prev) => applySaveOutcomes(prev, outcomes, savedSnapshots, now).tracks);
      if (failed > 0) {
        notify(`Saved: ${saved}, errors: ${failed}`, true);
        return { ok: false, remainingModified: applied.remainingModifiedCount };
      }
      notify(`Saved tracks: ${saved}`);
      return { ok: true, remainingModified: applied.remainingModifiedCount };
    } catch (e) {
      notify(`Save error: ${String(e)}`, true);
      return { ok: false, remainingModified: modifiedCountRef.current };
    } finally {
      endFileOp("saving");
    }
  }, [playingId, notify, tryBeginFileOp, endFileOp]);

  // Keyboard shortcuts
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const tag = (e.target as HTMLElement)?.tagName;
      const editing = tag === "INPUT" || tag === "TEXTAREA";
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "s") {
        e.preventDefault();
        if (!fileOpLockRef.current.isBusy()) saveAll();
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "o") {
        e.preventDefault();
        if (!fileOpLockRef.current.isBusy()) {
          if (e.shiftKey) pickFolder();
          else pickFiles();
        }
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "a" && !editing) {
        e.preventDefault();
        setSelectedIds(new Set(filteredTracks.map((t) => t.id)));
      } else if ((e.ctrlKey || e.metaKey) && e.shiftKey && e.key.toLowerCase() === "p" && tracks.length > 0) {
        e.preventDefault();
        setShowFilenameModal(true);
      } else if (
        tracks.length > 0 &&
        (((e.ctrlKey || e.metaKey) && e.shiftKey && e.key.toLowerCase() === "f") ||
          ((e.ctrlKey || e.metaKey) && !e.shiftKey && e.key.toLowerCase() === "h" && !editing))
      ) {
        e.preventDefault();
        setShowFindReplaceModal(true);
      } else if ((e.ctrlKey || e.metaKey) && e.shiftKey && e.key.toLowerCase() === "m" && tracks.length > 0) {
        e.preventDefault();
        if (!fileOpLockRef.current.isBusy()) setShowOrganizeModal(true);
      } else if ((e.ctrlKey || e.metaKey) && e.shiftKey && e.key.toLowerCase() === "e" && tracks.length > 0) {
        e.preventDefault();
        setShowExportModal(true);
      } else if (e.key === " " && !editing) {
        const target = isPlaying
          ? tracks.find((t) => t.id === playingId) ?? playingTrack
          : singleSelected ?? playingTrack ?? tracks[0] ?? null;
        if (target) {
          e.preventDefault();
          togglePlay(target);
        }
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  });

  // Sync custom accent color to CSS variables & persist
  useEffect(() => {
    const rgb = parseHexRgb(accentHex);
    if (!rgb) return;
    const root = document.documentElement.style;
    root.setProperty("--accent", accentHex);
    root.setProperty("--accent-hover", adjustHexBrightness(accentHex, 20));
    root.setProperty("--accent-rgb", `${rgb[0]}, ${rgb[1]}, ${rgb[2]}`);
    try {
      localStorage.setItem("tagcraft.ui.accentHex", accentHex);
    } catch {
      // ignore storage errors
    }
  }, [accentHex]);

  // Sync audio element volume & persist preference
  useEffect(() => {
    if (audioRef.current) {
      audioRef.current.volume = isMuted ? 0 : volume;
    }
    try {
      localStorage.setItem("tagcraft.player.volume", String(volume));
      localStorage.setItem("tagcraft.player.muted", String(isMuted));
    } catch {
      // ignore storage errors
    }
  }, [volume, isMuted]);

  // Smooth 60fps playhead updates while playing
  useEffect(() => {
    if (!isPlaying) return;
    let rafId = 0;
    const tick = () => {
      const el = audioRef.current;
      if (el && !el.paused) {
        setCurrentTime(el.currentTime);
      }
      rafId = window.requestAnimationFrame(tick);
    };
    rafId = window.requestAnimationFrame(tick);
    return () => window.cancelAnimationFrame(rafId);
  }, [isPlaying]);

  const handleVolumeChange = (nextVol: number) => {
    const clamped = Math.min(1, Math.max(0, nextVol));
    setVolume(clamped);
    if (clamped > 0 && isMuted) {
      setIsMuted(false);
    }
  };

  const handleToggleMute = () => {
    if (isMuted) {
      setIsMuted(false);
      if (volume <= 0.001) {
        setVolume(0.5);
      }
    } else {
      setIsMuted(true);
    }
  };

  // Playback
  const playTrack = (track: TrackState, startAt?: number) => {
    const el = audioRef.current;
    if (!el) return;
    pendingSeekRef.current = startAt !== undefined && startAt > 0 ? startAt : null;
    setPlayingId(track.id);
    setDuration(track.properties.duration);
    setCurrentTime(startAt ?? 0);
    el.src = convertFileSrc(track.path);
    el.volume = isMuted ? 0 : volume;
    el.play().catch(() => {});
    setIsPlaying(true);
  };

  const togglePlay = (track: TrackState) => {
    const el = audioRef.current;
    if (!el) return;
    if (playingId === track.id) {
      if (isPlaying) {
        el.pause();
        setIsPlaying(false);
      } else {
        el.play().catch(() => {});
        setIsPlaying(true);
      }
    } else {
      playTrack(track);
    }
  };

  const seekActiveTrack = (seconds: number) => {
    if (!playingTrack) return;
    const el = audioRef.current;
    if (!el) return;
    const maxDur = Math.max(0, playingId === playingTrack.id && duration > 0 ? duration : playingTrack.properties.duration);
    const clamped = Math.min(maxDur, Math.max(0, seconds));
    if (playingId === playingTrack.id) {
      el.currentTime = clamped;
      setCurrentTime(clamped);
    } else {
      playTrack(playingTrack, clamped);
    }
  };

  const navigationList = useMemo(() => {
    if (playingTrack && filteredTracks.some((t) => t.id === playingTrack.id)) {
      return filteredTracks;
    }
    return tracks;
  }, [filteredTracks, tracks, playingTrack]);

  const activeNavIndex = useMemo(() => {
    if (!playingTrack) return -1;
    return navigationList.findIndex((t) => t.id === playingTrack.id);
  }, [navigationList, playingTrack]);

  const canPlayPrevious =
    activeNavIndex > 0 ||
    (playingTrack !== null && playingId === playingTrack.id && currentTime > 1.5);
  const canPlayNext = activeNavIndex >= 0 && activeNavIndex + 1 < navigationList.length;

  const scrollTrackRowIntoView = useCallback((trackId: string) => {
    window.requestAnimationFrame(() => {
      const container = listScrollRef.current;
      if (!container) return;
      const row = container.querySelector<HTMLElement>(`[data-track-id="${CSS.escape(trackId)}"]`);
      row?.scrollIntoView({ behavior: "smooth", block: "center" });
    });
  }, []);

  const revealTrackInList = useCallback(
    (trackId: string) => {
      if (!tracks.some((t) => t.id === trackId)) return;
      if (!filteredTracks.some((t) => t.id === trackId)) {
        setActiveFilter("all");
        setSearchQuery("");
      }
      setSelectedIds(new Set([trackId]));
      setLastClickedId(trackId);
      setHighlightedTrackId(trackId);
      if (highlightTimerRef.current) window.clearTimeout(highlightTimerRef.current);
      highlightTimerRef.current = window.setTimeout(() => {
        setHighlightedTrackId((cur) => (cur === trackId ? null : cur));
      }, 900);
      scrollTrackRowIntoView(trackId);
    },
    [tracks, filteredTracks, scrollTrackRowIntoView]
  );

  const playAdjacentTrack = (delta: number) => {
    if (navigationList.length === 0 || activeNavIndex < 0) return;
    if (delta < 0 && activeNavIndex === 0) {
      seekActiveTrack(0);
      return;
    }
    const targetIdx = activeNavIndex + delta;
    if (targetIdx < 0 || targetIdx >= navigationList.length) return;
    const target = navigationList[targetIdx];
    setSelectedIds(new Set([target.id]));
    setLastClickedId(target.id);
    playTrack(target);
    scrollTrackRowIntoView(target.id);
  };

  // Row selection
  const handleRowClick = (e: React.MouseEvent, id: string) => {
    if (e.shiftKey && lastClickedId) {
      const a = filteredTracks.findIndex((t) => t.id === lastClickedId);
      const b = filteredTracks.findIndex((t) => t.id === id);
      if (a >= 0 && b >= 0) {
        const range = filteredTracks.slice(Math.min(a, b), Math.max(a, b) + 1).map((t) => t.id);
        setSelectedIds((prev) => (e.ctrlKey || e.metaKey ? new Set([...prev, ...range]) : new Set(range)));
        return;
      }
    }
    if (e.ctrlKey || e.metaKey) {
      setSelectedIds((prev) => {
        const next = new Set(prev);
        if (next.has(id)) next.delete(id);
        else next.add(id);
        return next;
      });
      setLastClickedId(id);
    } else {
      setSelectedIds(new Set([id]));
      setLastClickedId(id);
    }
  };

  // Editing helpers
  const updateSingleField = (id: string, field: EditableField, value: string) => {
    setTracks((prev) => prev.map((t) => (t.id === id ? { ...t, draft: { ...t.draft, [field]: value } } : t)));
  };

  const updateBatchField = (field: EditableField, value: string) => {
    setTracks((prev) =>
      prev.map((t) => (selectedIds.has(t.id) ? { ...t, draft: { ...t.draft, [field]: value } } : t))
    );
  };

  const revertTracks = (ids?: Set<string>) => {
    setTracks((prev) =>
      prev.map((t) => {
        if (ids && !ids.has(t.id)) return t;
        return { ...t, draft: { ...t.original }, status: { kind: "idle" }, selectedCandidateId: null };
      })
    );
    notify("Changes reverted");
  };

  const numberSelected = () => {
    const targetIds = selectedIds.size > 0 ? selectedIds : new Set(tracks.map((t) => t.id));
    let i = 0;
    const total = String(targetIds.size);
    setTracks((prev) =>
      prev.map((t) => {
        if (!targetIds.has(t.id)) return t;
        i++;
        return { ...t, draft: { ...t.draft, trackNumber: String(i), trackTotal: total } };
      })
    );
    notify(`Numbered tracks: ${targetIds.size}`);
  };

  const cleanJunkAll = () => {
    const targetIds = selectedIds.size > 1 ? selectedIds : new Set(tracks.map((t) => t.id));
    setTracks((prev) =>
      prev.map((t) => {
        if (!targetIds.has(t.id)) return t;
        return {
          ...t,
          draft: {
            ...t.draft,
            title: cleanJunkText(t.draft.title),
            artist: cleanJunkText(t.draft.artist),
            album: cleanJunkText(t.draft.album),
            comment: cleanJunkText(t.draft.comment),
          },
        };
      })
    );
    notify(`Cleaned junk characters and URLs (${targetIds.size})`);
  };

  const openCoverGallery = () => {
    const t = singleSelected ?? selectedTracks[0];
    if (t) {
      const q = [t.draft.artist, t.draft.album || t.draft.title].filter(Boolean).join(" ") || cleanJunkText(t.fileBaseName);
      setCoverQuery(q);
      setShowCoverModal(true);
      runCoverSearch(q);
    } else {
      setShowCoverModal(true);
    }
  };

  const runCoverSearch = async (q: string) => {
    if (!q.trim()) return;
    setCoverLoading(true);
    try {
      const res = await invoke<CoverArtOption[]>("search_covers", { query: q });
      setCoverResults(res);
    } finally {
      setCoverLoading(false);
    }
  };

  const applyCoverOption = async (opt: CoverArtOption) => {
    const targets = selectedIds.size > 0 ? selectedIds : new Set(tracks.map((t) => t.id));
    const art = await invoke<ArtworkPayload | null>("fetch_artwork_url", { url: opt.fullResUrl });
    if (art) {
      setTracks((prev) => prev.map((t) => (targets.has(t.id) ? { ...t, draft: { ...t.draft, artwork: art } } : t)));
      notify(`HD cover art applied (${art.width}×${art.height})`);
      setShowCoverModal(false);
    } else {
      notify("Failed to download cover art", true);
    }
  };

  const applyFilenameUpdates = (
    updates: Map<string, AudioMetadata>,
    updatedCount: number,
    unmatchedCount: number
  ) => {
    setTracks((prev) =>
      prev.map((t) => {
        const nextMeta = updates.get(t.id);
        if (!nextMeta) return t;
        return { ...t, draft: { ...nextMeta, artwork: t.draft.artwork } };
      })
    );
    if (updatedCount > 0 && unmatchedCount > 0) {
      notify(`Staged tags for ${updatedCount} tracks (${unmatchedCount} unmatched)`);
    } else if (updatedCount > 0) {
      notify(`Staged tags for ${updatedCount} tracks`);
    } else if (unmatchedCount > 0) {
      notify("No files matched the pattern", true);
    } else {
      notify("No fields changed");
    }
  };

  const applyFindReplaceUpdates = (updates: Map<string, AudioMetadata>, totalMatches: number) => {
    setTracks((prev) =>
      prev.map((t) => {
        const nextMeta = updates.get(t.id);
        if (!nextMeta) return t;
        return { ...t, draft: { ...nextMeta, artwork: t.draft.artwork } };
      })
    );
    notify(`Updated ${updates.size} tracks (${totalMatches} matches staged)`);
  };

  const stopAndUnloadPlayer = useCallback(() => {
    const el = audioRef.current;
    if (el) {
      el.pause();
      el.removeAttribute("src");
      el.load();
    }
    setIsPlaying(false);
    setPlayingId(null);
    setCurrentTime(0);
    setDuration(0);
  }, []);

  const performClearList = useCallback(() => {
    if (isAutoTagging) {
      invoke("cancel_batch_lookup").catch(() => {});
    }
    stopAndUnloadPlayer();
    setTracks([]);
    setSelectedIds(new Set());
    setLastClickedId(null);
    setOpenedFolders([]);
  }, [isAutoTagging, stopAndUnloadPlayer]);

  const requestClearList = useCallback(() => {
    const decision = evaluateCloseGuard(modifiedCountRef.current, fileOpLockRef.current.current());
    if (decision === "blockBusy") {
      notify("Wait for the current file operation to finish first", true);
      return;
    }
    if (decision === "promptUnsaved") {
      setUnsavedPrompt({ action: "clear", count: modifiedCountRef.current });
      return;
    }
    performClearList();
  }, [notify, performClearList]);

  const handleUnsavedDiscard = async () => {
    if (!unsavedPrompt || promptSaving) return;
    const action = unsavedPrompt.action;
    setUnsavedPrompt(null);
    if (action === "clear") {
      performClearList();
    } else {
      await getCurrentWindow().destroy();
    }
  };

  const handleUnsavedSave = async () => {
    if (!unsavedPrompt || promptSaving) return;
    const action = unsavedPrompt.action;
    setPromptSaving(true);
    const result = await saveAll();
    setPromptSaving(false);
    const decision = evaluatePostSaveAction(
      result.ok,
      result.remainingModified,
      fileOpLockRef.current.current()
    );
    if (decision === "proceed") {
      setUnsavedPrompt(null);
      if (action === "clear") {
        performClearList();
      } else {
        await getCurrentWindow().destroy();
      }
    } else if (decision === "reprompt") {
      setUnsavedPrompt({ action, count: result.remainingModified });
    } else if (decision === "blockBusy") {
      setUnsavedPrompt(null);
      notify("Wait for the current file operation to finish first", true);
    } else {
      setUnsavedPrompt(null);
    }
  };

  const handleBeforeOrganizeMove = (movingIds: Set<string>) => {
    if (playingId && movingIds.has(playingId)) {
      stopAndUnloadPlayer();
    }
  };

  const handleOrganizeExecuted = (summary: OrganizeExecutionSummary, mode: OrganizeMode) => {
    if (mode === "move") {
      const movedMap = new Map(
        summary.outcomes.filter((o) => o.ok && o.movedOrCopied).map((o) => [o.id, o])
      );
      if (movedMap.size > 0) {
        setTracks((prev) =>
          prev.map((t) => {
            const out = movedMap.get(t.id);
            if (!out) return t;
            return {
              ...t,
              path: out.destinationPath,
              fileName: out.newFileName,
              fileBaseName: out.newFileBaseName,
              parentFolder: out.newParentFolder,
            };
          })
        );
      }
    }
    const verb = mode === "move" ? "Moved" : "Copied";
    if (summary.failedCount > 0) {
      notify(`${verb} ${summary.succeededCount}, skipped ${summary.skippedCount}, failed ${summary.failedCount}`, true);
    } else if (summary.succeededCount > 0) {
      const emptyNote =
        summary.removedEmptyFolders > 0 ? ` · removed ${summary.removedEmptyFolders} empty folders` : "";
      notify(`${verb} ${summary.succeededCount} files${emptyNote}`);
    } else {
      notify("All files are already organized or skipped");
    }
  };

  const applyRenameFiles = async () => {
    if (!tryBeginFileOp("renaming")) {
      notify("Another file operation is already in progress", true);
      return;
    }
    try {
      const targets = renameOnlySelected && selectedIds.size > 0 ? selectedTracks : tracks;
      const outcomes = await invoke<RenameTrackOutcome[]>("rename_tracks", {
        inputs: targets.map((t) => ({
          id: t.id,
          path: t.path,
          newFileName: buildProposedFileName(t, renameTemplate),
        })),
      });
      const map = new Map(outcomes.map((o) => [o.id, o]));
      let okCount = 0;
      setTracks((prev) =>
        prev.map((t) => {
          const out = map.get(t.id);
          if (!out || !out.ok) return t;
          if (out.newFileName !== t.fileName) okCount++;
          const dot = out.newFileName.lastIndexOf(".");
          const base = dot >= 0 ? out.newFileName.slice(0, dot) : out.newFileName;
          return { ...t, path: out.newPath, fileName: out.newFileName, fileBaseName: base };
        })
      );
      setShowRenameModal(false);
      notify(okCount > 0 ? `Renamed files: ${okCount}` : "Filenames already match the pattern");
    } finally {
      endFileOp("renaming");
    }
  };

  const pct = progress.total > 0 ? Math.min(100, (progress.done / progress.total) * 100) : 0;

  return (
    <div className="app-shell" onClick={() => { if (showToolsMenu) setShowToolsMenu(false); if (showSettings) setShowSettings(false); if (showAccentPicker) setShowAccentPicker(false); }}>
      <audio
        ref={audioRef}
        onTimeUpdate={(e) => setCurrentTime(e.currentTarget.currentTime)}
        onLoadedMetadata={(e) => {
          const el = e.currentTarget;
          const dur = el.duration || 0;
          setDuration(dur);
          if (pendingSeekRef.current !== null) {
            const target = Math.min(dur > 0 ? dur : pendingSeekRef.current, Math.max(0, pendingSeekRef.current));
            el.currentTime = target;
            setCurrentTime(target);
            pendingSeekRef.current = null;
          }
        }}
        onEnded={() => {
          setIsPlaying(false);
          setCurrentTime(0);
        }}
      />

      {/* Toolbar */}
      <header className="toolbar">
        <div className="toolbar-row">
          <div className="brand-mark">
            <img
              src={appIconUrl}
              alt="TagCraft"
              width={22}
              height={22}
              style={{ borderRadius: 5, display: "block", boxShadow: "0 1px 4px rgba(0,0,0,0.35)" }}
            />
            <span>TagCraft</span>
          </div>

          <button className="btn" onClick={pickFiles} disabled={isFileOpBusy} title="Add files (Ctrl+O)">
            <Plus size={14} /> Add
          </button>

          {tracks.length > 0 && (
            <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
              <button className="btn" onClick={() => setShowToolsMenu((v) => !v)}>
                <Wrench size={13} /> Tools <ChevronDown size={12} />
              </button>
              {showToolsMenu && (
                <div className="popover-menu left" style={{ width: 255 }}>
                  <button className="menu-item" onClick={() => { setShowToolsMenu(false); setShowFilenameModal(true); }}>
                    <Pencil size={14} /> <span style={{ flex: 1 }}>Tags from Filename / Path…</span>
                    <span style={{ fontSize: 10, color: "var(--text-ter)" }}>Ctrl+⇧P</span>
                  </button>
                  <button className="menu-item" onClick={() => { setShowToolsMenu(false); setShowFindReplaceModal(true); }}>
                    <Replace size={14} /> <span style={{ flex: 1 }}>Find & Replace / Transform…</span>
                    <span style={{ fontSize: 10, color: "var(--text-ter)" }}>Ctrl+⇧F</span>
                  </button>
                  <button className="menu-item" disabled={isFileOpBusy} onClick={() => { setShowToolsMenu(false); setShowOrganizeModal(true); }}>
                    <FolderInput size={14} /> <span style={{ flex: 1 }}>Organize / Move to Folders…</span>
                    <span style={{ fontSize: 10, color: "var(--text-ter)" }}>Ctrl+⇧M</span>
                  </button>
                  <button className="menu-item" disabled={isFileOpBusy} onClick={() => { setShowToolsMenu(false); setShowRenameModal(true); }}>
                    <FolderOpen size={14} /> Rename Files from Tags…
                  </button>
                  <div className="menu-sep" />
                  <button className="menu-item" onClick={() => { setShowToolsMenu(false); setShowExportModal(true); }}>
                    <Download size={14} /> <span style={{ flex: 1 }}>Export Tracklist…</span>
                    <span style={{ fontSize: 10, color: "var(--text-ter)" }}>Ctrl+⇧E</span>
                  </button>
                  <div className="menu-sep" />
                  <button className="menu-item" onClick={() => { setShowToolsMenu(false); cleanJunkAll(); }}>
                    <Wand2 size={14} /> Clean Junk & URLs
                  </button>
                  <button className="menu-item" onClick={() => { setShowToolsMenu(false); numberSelected(); }}>
                    <ListOrdered size={14} /> Number Tracks (1…N)
                  </button>
                  <div className="menu-sep" />
                  <button className="menu-item" disabled={modifiedCount === 0} onClick={() => { setShowToolsMenu(false); revertTracks(); }}>
                    <RotateCcw size={14} /> Revert All Changes
                  </button>
                  <button className="menu-item danger" disabled={isFileOpBusy} onClick={() => { setShowToolsMenu(false); requestClearList(); }}>
                    <Trash2 size={14} /> Clear List
                  </button>
                </div>
              )}
            </div>
          )}

          {tracks.length > 0 && (
            <div className="search-box">
              <Search size={13} color="var(--text-sec)" />
              <input
                placeholder="Filter by title, artist, album…"
                value={searchQuery}
                onChange={(e) => setSearchQuery(e.target.value)}
              />
              {searchQuery && (
                <button className="row-play" style={{ width: 18, height: 18 }} onClick={() => setSearchQuery("")}>
                  <X size={12} />
                </button>
              )}
            </div>
          )}

          <div className="spacer" />

          {tracks.length > 0 && (
            <>
              {isAutoTagging ? (
                <div className="progress-pill">
                  <Loader2 size={14} className="spin" color="#9ba8ff" />
                  <div>
                    <div style={{ fontSize: 11.5, fontWeight: 600 }}>
                      Searching {progress.done}/{progress.total}{" "}
                      <span style={{ color: "var(--text-sec)", fontWeight: 400 }}>· found {progress.found}</span>
                    </div>
                    <div className="progress-track">
                      <div className="progress-fill" style={{ width: `${pct}%` }} />
                    </div>
                  </div>
                  <button
                    className="btn btn-icon"
                    style={{ width: 24, height: 24, background: "var(--danger-soft)", borderColor: "transparent", color: "var(--danger)" }}
                    onClick={stopAutoTag}
                    title="Stop search"
                  >
                    <Square size={10} fill="currentColor" />
                  </button>
                </div>
              ) : (
                <div style={{ display: "flex", gap: 5 }}>
                  <button className="btn btn-primary" onClick={() => startAutoTag(selectedIds.size > 1)}>
                    <Sparkles size={13} />
                    {selectedIds.size > 1 ? `Auto-Tag (${selectedIds.size})` : "Auto-Tag All & Covers"}
                  </button>
                  <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
                    <button className="btn btn-icon" onClick={() => setShowSettings((v) => !v)} title="Auto-tag settings">
                      <SlidersHorizontal size={13} />
                    </button>
                    {showSettings && (
                      <div className="popover-menu" style={{ width: 340, maxHeight: 520, overflowY: "auto", padding: 12 }}>
                        <div style={{ fontWeight: 600, fontSize: 12.5, padding: "2px 4px 8px" }}>Auto-Tag Settings</div>

                        <div className="settings-row" style={{ gap: 8 }}>
                          <span>Search mode</span>
                          <select
                            className="field-input"
                            style={{ width: 168, padding: "3px 6px", fontSize: 11.5 }}
                            value={options.searchMode}
                            onChange={(e) => setOptions({ ...options, searchMode: e.target.value as SearchMode })}
                          >
                            <option value="albumFirst">Auto (Album-First)</option>
                            <option value="trackByTrack">Track-by-Track</option>
                          </select>
                        </div>

                        <label className="settings-row">
                          <span>Overwrite existing tags</span>
                          <input
                            type="checkbox"
                            checked={options.overwriteExistingTags}
                            onChange={(e) => setOptions({ ...options, overwriteExistingTags: e.target.checked })}
                          />
                        </label>
                        <label className="settings-row">
                          <span>Download HD cover art (1000×1000)</span>
                          <input
                            type="checkbox"
                            checked={options.fetchArtwork}
                            onChange={(e) => setOptions({ ...options, fetchArtwork: e.target.checked })}
                          />
                        </label>
                        <div className="menu-sep" />
                        <div style={{ fontSize: 11, color: "var(--text-sec)", padding: "2px 4px 4px", fontWeight: 600 }}>Metadata Sources</div>
                        <label className="settings-row">
                          <span>iTunes / Apple Music</span>
                          <input
                            type="checkbox"
                            checked={options.useItunes}
                            onChange={(e) => setOptions({ ...options, useItunes: e.target.checked })}
                          />
                        </label>
                        <label className="settings-row">
                          <span>Deezer (BPM, electronic)</span>
                          <input
                            type="checkbox"
                            checked={options.useDeezer}
                            onChange={(e) => setOptions({ ...options, useDeezer: e.target.checked })}
                          />
                        </label>
                        <label className="settings-row">
                          <span>MusicBrainz + Cover Art Archive</span>
                          <input
                            type="checkbox"
                            checked={options.useMusicbrainzFallback}
                            onChange={(e) => setOptions({ ...options, useMusicbrainzFallback: e.target.checked })}
                          />
                        </label>
                        <label className="settings-row">
                          <span>Discogs (vinyl, electronic, labels)</span>
                          <input
                            type="checkbox"
                            checked={options.useDiscogs}
                            onChange={(e) => setOptions({ ...options, useDiscogs: e.target.checked })}
                          />
                        </label>
                        <label className="settings-row">
                          <span>AcoustID / Chromaprint</span>
                          <input
                            type="checkbox"
                            checked={options.useAcoustid}
                            onChange={(e) => setOptions({ ...options, useAcoustid: e.target.checked })}
                          />
                        </label>
                        <div className="menu-sep" />

                        <div style={{ padding: "4px 4px 6px", display: "flex", flexDirection: "column", gap: 5 }}>
                          <div style={{ display: "flex", justifyContent: "space-between", fontSize: 11, color: "var(--text-sec)" }}>
                            <span>Discogs Personal Access Token</span>
                            <a href="https://www.discogs.com/settings/developers" target="_blank" rel="noreferrer" style={{ color: "#9ba8ff" }}>
                              Get Token
                            </a>
                          </div>
                          <div style={{ display: "flex", gap: 5 }}>
                            <input
                              type="password"
                              className="field-input"
                              placeholder="Optional token"
                              style={{ flex: 1, fontSize: 11.5, padding: "4px 7px" }}
                              value={discogsToken}
                              onChange={(e) => {
                                const v = e.target.value;
                                setDiscogsToken(v);
                                setDiscogsTestMsg(null);
                                persistCredentials(v, acoustidApiKey);
                              }}
                            />
                            <button
                              className="btn"
                              style={{ padding: "3px 9px", fontSize: 11 }}
                              disabled={!discogsToken.trim() || testingDiscogs}
                              onClick={testDiscogs}
                            >
                              {testingDiscogs ? <Loader2 size={11} className="spin" /> : "Test"}
                            </button>
                          </div>
                          {discogsTestMsg && (
                            <div style={{ fontSize: 10.5, color: discogsTestMsg.ok ? "var(--success)" : "var(--danger)" }}>
                              {discogsTestMsg.text}
                            </div>
                          )}
                        </div>

                        <div style={{ padding: "4px 4px 6px", display: "flex", flexDirection: "column", gap: 5 }}>
                          <div style={{ display: "flex", justifyContent: "space-between", fontSize: 11, color: "var(--text-sec)" }}>
                            <span>AcoustID API Key</span>
                            <a href="https://acoustid.org/new-application" target="_blank" rel="noreferrer" style={{ color: "#9ba8ff" }}>
                              acoustid.org
                            </a>
                          </div>
                          <input
                            type="password"
                            className="field-input"
                            placeholder="Optional API key"
                            style={{ fontSize: 11.5, padding: "4px 7px" }}
                            value={acoustidApiKey}
                            onChange={(e) => {
                              const v = e.target.value;
                              setAcoustidApiKey(v);
                              persistCredentials(discogsToken, v);
                            }}
                          />
                          <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", fontSize: 10.5, color: "var(--text-sec)", gap: 6 }}>
                            <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>
                              {fpcalcStatus.available ? (
                                <>fpcalc: {fpcalcStatus.path}</>
                              ) : (
                                <>
                                  fpcalc not found ·{" "}
                                  <a href="https://acoustid.org/chromaprint" target="_blank" rel="noreferrer" style={{ color: "#9ba8ff" }}>
                                    Chromaprint
                                  </a>
                                </>
                              )}
                            </span>
                            <button className="btn btn-icon" style={{ padding: 3 }} onClick={refreshFpcalcStatus} title="Re-check fpcalc">
                              <RefreshCw size={10} />
                            </button>
                          </div>
                        </div>

                        <div className="menu-sep" />
                        <div className="settings-row">
                          <span>Concurrent threads</span>
                          <input
                            type="number"
                            min={2}
                            max={16}
                            step={2}
                            value={options.maxConcurrency}
                            onChange={(e) => setOptions({ ...options, maxConcurrency: Math.max(1, Math.min(16, Number(e.target.value) || 8)) })}
                            className="field-input"
                            style={{ width: 58, textAlign: "center", padding: "3px 5px" }}
                          />
                        </div>

                        <div className="menu-sep" />
                        <div style={{ fontSize: 11, color: "var(--text-sec)", padding: "2px 4px 4px", fontWeight: 600 }}>Local Release Cache</div>
                        <label className="settings-row">
                          <span>Bypass cache on search</span>
                          <input
                            type="checkbox"
                            checked={Boolean(options.bypassCache)}
                            onChange={(e) => setOptions({ ...options, bypassCache: e.target.checked })}
                          />
                        </label>
                        <div className="settings-row" style={{ gap: 6 }}>
                          <button
                            className="btn btn-secondary"
                            style={{ padding: "3px 10px", fontSize: 11 }}
                            onClick={async () => {
                              try {
                                const removed = await invoke<number>("clear_lookup_cache");
                                notify(`Cleared ${removed} cached release entries`);
                              } catch (err) {
                                notify(`Failed to clear cache: ${String(err)}`, true);
                              }
                            }}
                          >
                            Clear Cache
                          </button>
                        </div>

                        <div className="menu-sep" />
                        <div style={{ fontSize: 11, color: "var(--text-sec)", padding: "2px 4px 4px", fontWeight: 600 }}>Updates</div>
                        <label className="settings-row">
                          <span>Check automatically on launch</span>
                          <input
                            type="checkbox"
                            checked={autoCheckUpdates}
                            onChange={(e) => {
                              const next = e.target.checked;
                              setAutoCheckUpdates(next);
                              localStorage.setItem(AUTO_UPDATE_KEY, String(next));
                            }}
                          />
                        </label>
                        <div className="settings-row" style={{ paddingTop: 4 }}>
                          <button
                            className="btn"
                            style={{ padding: "4px 9px", fontSize: 11 }}
                            disabled={checkingUpdates}
                            onClick={() => checkForUpdates(true)}
                          >
                            {checkingUpdates ? <Loader2 size={11} className="spin" /> : null}
                            Check for Updates
                          </button>
                          <span style={{ fontSize: 10.5, color: "var(--text-ter)" }}>v{currentVersion}</span>
                        </div>
                      </div>
                    )}
                  </div>
                </div>
              )}

              <button
                className={`btn ${modifiedCount > 0 ? "btn-success" : ""}`}
                disabled={modifiedCount === 0 || isFileOpBusy}
                onClick={saveAll}
                title="Save all changes (Ctrl+S)"
              >
                {isSaving ? <Loader2 size={13} className="spin" /> : <CheckCircle2 size={13} />}
                {modifiedCount > 0 ? `Save (${modifiedCount})` : "Save"}
              </button>

              <button
                className={`btn btn-icon ${showInspector ? "active" : ""}`}
                onClick={() => setShowInspector((v) => !v)}
                title="Show / hide inspector"
              >
                <PanelRight size={14} />
              </button>
            </>
          )}

          {tracks.length === 0 && <div className="spacer" />}

          <div className="popover-anchor" onClick={(e) => e.stopPropagation()}>
            <button
              className="btn btn-icon"
              onClick={() => setShowAccentPicker((v) => !v)}
              title="Accent Color"
            >
              <span className="accent-dot" />
            </button>
            {showAccentPicker && (
              <div className="popover-menu" style={{ width: 224, padding: 12 }}>
                <div style={{ display: "flex", alignItems: "center", justifyContent: "space-between", marginBottom: 8 }}>
                  <span style={{ fontWeight: 600, fontSize: 12 }}>Accent Color</span>
                  {accentHex.toUpperCase() !== DEFAULT_ACCENT_HEX && (
                    <button
                      type="button"
                      style={{ border: "none", background: "transparent", color: "var(--accent)", fontSize: 11, fontWeight: 500 }}
                      onClick={() => setAccentHex(DEFAULT_ACCENT_HEX)}
                    >
                      Reset
                    </button>
                  )}
                </div>
                <div className="accent-swatches">
                  {ACCENT_PRESETS.map((p) => (
                    <button
                      key={p.hex}
                      type="button"
                      className={`accent-swatch ${accentHex.toUpperCase() === p.hex ? "active" : ""}`}
                      style={{ background: p.hex }}
                      title={p.name}
                      onClick={() => setAccentHex(p.hex)}
                    />
                  ))}
                </div>
                <label className="accent-custom-row">
                  <span>Custom Color…</span>
                  <input
                    type="color"
                    className="accent-color-input"
                    value={accentHex}
                    onChange={(e) => setAccentHex(e.target.value)}
                  />
                </label>
              </div>
            )}
          </div>
        </div>

        {availableUpdate && (
          <div
            style={{
              display: "flex",
              alignItems: "center",
              justifyContent: "space-between",
              gap: 12,
              padding: "7px 14px",
              background: "rgba(99, 102, 241, 0.14)",
              borderBottom: "1px solid var(--hairline)",
              fontSize: 12,
            }}
          >
            <div style={{ minWidth: 0 }}>
              <strong>TagCraft {availableUpdate.version}</strong> is available (current: v{currentVersion})
              {availableUpdate.notes && (
                <span style={{ color: "var(--text-sec)", marginLeft: 8 }}>
                  — {availableUpdate.notes.split("\n")[0].replace(/^[-*]\s*/, "")}
                </span>
              )}
            </div>
            <div style={{ display: "flex", alignItems: "center", gap: 6, flexShrink: 0 }}>
              <a
                href={availableUpdate.releaseUrl}
                target="_blank"
                rel="noreferrer"
                className="btn btn-primary"
                style={{ padding: "3px 10px", fontSize: 11.5, textDecoration: "none" }}
              >
                <ExternalLink size={11} /> Open Release Page
              </a>
              <button className="btn btn-icon" style={{ padding: 3 }} onClick={() => setAvailableUpdate(null)} title="Dismiss">
                <X size={12} />
              </button>
            </div>
          </div>
        )}

        {tracks.length > 0 && (
          <div className="toolbar-filters">
            <button className={`chip ${activeFilter === "all" ? "active-accent" : ""}`} onClick={() => setActiveFilter("all")}>
              All <span className="chip-count">{tracks.length}</span>
            </button>
            <button className={`chip ${activeFilter === "modified" ? "active-success" : ""}`} onClick={() => setActiveFilter("modified")}>
              Modified <span className="chip-count">{modifiedCount}</span>
            </button>
            <button className={`chip ${activeFilter === "missingArtwork" ? "active-warning" : ""}`} onClick={() => setActiveFilter("missingArtwork")}>
              No Cover <span className="chip-count">{missingArtCount}</span>
            </button>
            {(notFoundCount > 0 || activeFilter === "notFound") && (
              <button className={`chip ${activeFilter === "notFound" ? "active-danger" : ""}`} onClick={() => setActiveFilter("notFound")}>
                Not Found <span className="chip-count">{notFoundCount}</span>
              </button>
            )}
            <div className="spacer" />
            {selectedIds.size > 0 && (
              <span style={{ fontSize: 11.5, color: "var(--text-sec)" }}>Selected: {selectedIds.size}</span>
            )}
          </div>
        )}
      </header>

      {/* Main Content */}
      {tracks.length === 0 ? (
        <main className="empty-zone">
          <div className={`drop-card ${isDragOver ? "drag-over" : ""}`}>
            <img
              src={appIconUrl}
              alt="TagCraft"
              width={80}
              height={80}
              style={{
                borderRadius: 18,
                display: "block",
                boxShadow: "0 10px 26px rgba(0,0,0,0.35)",
                border: isDragOver ? "2px solid var(--accent)" : "1px solid rgba(255,255,255,0.12)",
                transition: "transform 0.2s ease",
                transform: isDragOver ? "scale(1.06)" : "scale(1)",
              }}
            />
            <div>
              <h1 style={{ fontSize: 21, fontWeight: 650, letterSpacing: "-0.02em", marginBottom: 8 }}>
                {isDragOver ? "Drop to load tracks" : "Drop tracks or folders here"}
              </h1>
              <p style={{ color: "var(--text-sec)", fontSize: 13.5, lineHeight: 1.45 }}>
                Drop 100+ files at once — TagCraft quickly finds accurate tags & HD cover art
              </p>
            </div>
            <div style={{ display: "flex", gap: 10 }}>
              <button className="btn btn-primary" disabled={isFileOpBusy} onClick={pickFiles} style={{ padding: "8px 16px" }}>
                <Plus size={14} /> Add Files
              </button>
              <button className="btn" disabled={isFileOpBusy} onClick={pickFolder} style={{ padding: "8px 16px" }}>
                <FolderOpen size={14} /> Open Folder
              </button>
            </div>
            <div className="format-pills">
              {FORMATS.map((f) => (
                <span key={f} className="format-pill">
                  {f}
                </span>
              ))}
            </div>
          </div>
        </main>
      ) : (
        <main className="workspace">
          {/* Track Table */}
          <section className="list-pane">
            <div className="list-header">
              <span style={{ textAlign: "center" }}>#</span>
              <span />
              <span>Track / Artist</span>
              <span>Album</span>
              <span>Year</span>
              <span>Genre</span>
              <span style={{ textAlign: "right" }}>Format</span>
              <span style={{ textAlign: "right" }}>Status</span>
            </div>

            <div className="list-scroll" ref={listScrollRef}>
              {filteredTracks.map((track, idx) => {
                const diff = getModifiedFields(track.draft, track.original);
                const selected = selectedIds.has(track.id);
                const rowPlaying = playingId === track.id && isPlaying;
                const rowHighlighted = highlightedTrackId === track.id;
                return (
                  <div
                    key={track.id}
                    data-track-id={track.id}
                    className={`track-row ${selected ? "selected" : ""} ${rowHighlighted ? "highlighted" : ""}`}
                    onClick={(e) => handleRowClick(e, track.id)}
                  >
                    <button
                      className={`row-play ${rowPlaying ? "playing" : ""}`}
                      onClick={(e) => {
                        e.stopPropagation();
                        togglePlay(track);
                      }}
                    >
                      {rowPlaying ? <Volume2 size={13} /> : idx + 1}
                    </button>

                    <div className="art-thumb">
                      {track.draft.artwork ? (
                        <img src={track.draft.artwork.dataUrl} alt="" />
                      ) : (
                        <Music2 size={15} />
                      )}
                      {diff.has("artwork") && <span className="art-mod-dot" />}
                    </div>

                    <div className="cell-ellipsis">
                      <div className={`cell-title cell-ellipsis ${diff.has("title") ? "mod-text" : ""}`}>
                        {track.draft.title || track.fileBaseName}
                        {track.draft.trackNumber && (
                          <span style={{ marginLeft: 6, fontSize: 10, color: "var(--text-ter)" }}>
                            #{track.draft.trackNumber}
                          </span>
                        )}
                      </div>
                      <div className={`cell-sub cell-ellipsis ${diff.has("artist") ? "mod-text" : ""}`}>
                        {track.draft.artist || track.fileName}
                      </div>
                    </div>

                    <div className={`cell-ellipsis ${diff.has("album") ? "mod-text" : ""}`} style={{ fontSize: 12, color: "var(--text-sec)" }}>
                      {track.draft.album || "—"}
                    </div>

                    <div className={diff.has("year") ? "mod-text" : ""} style={{ fontSize: 12, color: "var(--text-sec)", fontVariantNumeric: "tabular-nums" }}>
                      {track.draft.year || "—"}
                    </div>

                    <div className={`cell-ellipsis ${diff.has("genre") ? "mod-text" : ""}`} style={{ fontSize: 11.5, color: "var(--text-sec)" }}>
                      {track.draft.genre || "—"}
                    </div>

                    <div style={{ textAlign: "right" }}>
                      <div style={{ fontSize: 11.5, color: "var(--text-sec)", fontVariantNumeric: "tabular-nums" }}>
                        {formatDuration(track.properties.duration)}
                      </div>
                      <div style={{ fontSize: 9.5, color: "var(--text-ter)", fontFamily: "ui-monospace, Consolas, monospace" }}>
                        {track.format}
                      </div>
                    </div>

                    <div style={{ textAlign: "right" }}>
                      {track.status.kind === "searching" && (
                        <span className="badge badge-accent">
                          <Loader2 size={10} className="spin" /> Searching…
                        </span>
                      )}
                      {track.status.kind === "matched" && (() => {
                        const p = Math.round(track.status.confidence * 100);
                        const cls = p >= 80 ? "badge-success" : p >= 62 ? "badge-warning" : "badge-accent";
                        return (
                          <span className={`badge ${cls}`}>
                            {track.status.source} {p}%
                          </span>
                        );
                      })()}
                      {track.status.kind === "notFound" && <span className="badge badge-danger">Not Found</span>}
                      {track.status.kind === "error" && <span className="badge badge-danger">Error</span>}
                      {track.status.kind === "idle" &&
                        (track.saveError ? (
                          <span className="badge badge-danger">Save Error</span>
                        ) : diff.size > 0 ? (
                          <span className="badge badge-accent">Modified</span>
                        ) : track.lastSavedAt ? (
                          <span className="badge badge-success">
                            <Check size={10} /> Saved
                          </span>
                        ) : (
                          <span style={{ fontSize: 11, color: "var(--text-ter)" }}>Ready</span>
                        ))}
                    </div>
                  </div>
                );
              })}
            </div>
          </section>

          {/* Inspector Panel */}
          {showInspector && (
            <aside className="inspector">
              {singleSelected ? (
                <>
                  {(() => {
                    const diff = getModifiedFields(singleSelected.draft, singleSelected.original);
                    return (
                      <>
                        <div className="artwork-card">
                          {singleSelected.draft.artwork ? (
                            <>
                              <img src={singleSelected.draft.artwork.dataUrl} alt="" />
                              <span className="artwork-res">
                                {singleSelected.draft.artwork.width}×{singleSelected.draft.artwork.height}
                              </span>
                            </>
                          ) : (
                            <Music2 size={46} />
                          )}
                        </div>

                        <div style={{ display: "flex", gap: 6 }}>
                          <button className="btn" style={{ flex: 1 }} onClick={openCoverGallery}>
                            <ImagePlus size={13} /> Find Cover
                          </button>
                          <button className="btn btn-icon" onClick={() => pickArtworkFile(new Set([singleSelected.id]))} title="Choose image from disk">
                            <FolderOpen size={13} />
                          </button>
                          {singleSelected.draft.artwork && (
                            <button
                              className="btn btn-icon"
                              style={{ color: "var(--danger)" }}
                              onClick={() =>
                                setTracks((prev) =>
                                  prev.map((t) =>
                                    t.id === singleSelected.id ? { ...t, draft: { ...t.draft, artwork: null } } : t
                                  )
                                )
                              }
                              title="Remove cover art"
                            >
                              <Trash2 size={13} />
                            </button>
                          )}
                        </div>

                        <div style={{ display: "flex", gap: 6 }}>
                          <button className="btn btn-primary" style={{ flex: 1 }} onClick={() => lookupSingle(singleSelected.id)}>
                            {singleSelected.status.kind === "searching" ? (
                              <Loader2 size={13} className="spin" />
                            ) : (
                              <Sparkles size={13} />
                            )}
                            Lookup
                          </button>
                          <button
                            className="btn btn-icon"
                            title="Refine query"
                            onClick={() =>
                              setCustomQueryModal({
                                id: singleSelected.id,
                                query: [singleSelected.draft.artist, singleSelected.draft.title].filter(Boolean).join(" - ") || singleSelected.fileBaseName,
                              })
                            }
                          >
                            <Search size={13} />
                          </button>
                          <button
                            className="btn btn-icon"
                            title="Fingerprint Lookup (AcoustID)"
                            onClick={() => lookupFingerprint(singleSelected.id)}
                          >
                            <AudioWaveform size={13} />
                          </button>
                          {diff.size > 0 && (
                            <button className="btn btn-icon" title="Revert changes" onClick={() => revertTracks(new Set([singleSelected.id]))}>
                              <RotateCcw size={13} />
                            </button>
                          )}
                        </div>

                        {singleSelected.candidates.length > 1 && (
                          <div style={{ display: "flex", flexDirection: "column", gap: 5 }}>
                            <div style={{ display: "flex", justifyContent: "space-between", fontSize: 11, color: "var(--text-sec)" }}>
                              <span>Match Candidates ({singleSelected.candidates.length})</span>
                              {singleSelected.candidates.length > 3 && (
                                <button
                                  style={{ background: "none", border: "none", color: "#9ba8ff", fontSize: 11 }}
                                  onClick={() => setShowAllCandidates((v) => !v)}
                                >
                                  {showAllCandidates ? "Collapse" : "All"}
                                </button>
                              )}
                            </div>
                            {(showAllCandidates ? singleSelected.candidates : singleSelected.candidates.slice(0, 3)).map((c) => (
                              <button
                                key={c.id}
                                className={`cand-item ${singleSelected.selectedCandidateId === c.id ? "active" : ""}`}
                                onClick={() => pickCandidate(singleSelected, c)}
                              >
                                {c.thumbnailUrl ? (
                                  <img src={c.thumbnailUrl} alt="" />
                                ) : (
                                  <div style={{ width: 30, height: 30, borderRadius: 5, background: "var(--surface)" }} />
                                )}
                                <div style={{ flex: 1, minWidth: 0 }}>
                                  <div className="cell-ellipsis" style={{ fontSize: 11.5, fontWeight: 500 }}>
                                    {c.metadata.title}
                                  </div>
                                  <div className="cell-ellipsis" style={{ fontSize: 10.5, color: "var(--text-sec)" }}>
                                    {[c.metadata.artist, c.metadata.album, c.metadata.year].filter(Boolean).join(" · ")}
                                  </div>
                                </div>
                                <div style={{ textAlign: "right", fontSize: 10, color: "var(--text-sec)" }}>
                                  <div style={{ fontWeight: 600 }}>{Math.round(c.score * 100)}%</div>
                                  <div>{c.source}</div>
                                </div>
                              </button>
                            ))}
                          </div>
                        )}

                        <FieldInput label="Title" value={singleSelected.draft.title} modified={diff.has("title")} onChange={(v) => updateSingleField(singleSelected.id, "title", v)} />
                        <FieldInput label="Artist" value={singleSelected.draft.artist} modified={diff.has("artist")} onChange={(v) => updateSingleField(singleSelected.id, "artist", v)} />
                        <FieldInput label="Album" value={singleSelected.draft.album} modified={diff.has("album")} onChange={(v) => updateSingleField(singleSelected.id, "album", v)} />
                        <FieldInput label="Album Artist" value={singleSelected.draft.albumArtist} modified={diff.has("albumArtist")} onChange={(v) => updateSingleField(singleSelected.id, "albumArtist", v)} />

                        <div className="grid-2">
                          <FieldInput label="Year" value={singleSelected.draft.year} modified={diff.has("year")} onChange={(v) => updateSingleField(singleSelected.id, "year", v)} />
                          <FieldInput label="Genre" value={singleSelected.draft.genre} modified={diff.has("genre")} onChange={(v) => updateSingleField(singleSelected.id, "genre", v)} />
                        </div>

                        <div className="grid-4">
                          <FieldInput label="Track" value={singleSelected.draft.trackNumber} modified={diff.has("trackNumber")} onChange={(v) => updateSingleField(singleSelected.id, "trackNumber", v)} />
                          <FieldInput label="Of" value={singleSelected.draft.trackTotal} modified={diff.has("trackTotal")} onChange={(v) => updateSingleField(singleSelected.id, "trackTotal", v)} />
                          <FieldInput label="Disc" value={singleSelected.draft.discNumber} modified={diff.has("discNumber")} onChange={(v) => updateSingleField(singleSelected.id, "discNumber", v)} />
                          <FieldInput label="BPM" value={singleSelected.draft.bpm} modified={diff.has("bpm")} onChange={(v) => updateSingleField(singleSelected.id, "bpm", v)} />
                        </div>

                        <div className="grid-2">
                          <FieldInput label="Label" value={singleSelected.draft.label || ""} modified={diff.has("label")} onChange={(v) => updateSingleField(singleSelected.id, "label", v)} />
                          <FieldInput label="Catalog #" value={singleSelected.draft.catalogNumber || ""} modified={diff.has("catalogNumber")} onChange={(v) => updateSingleField(singleSelected.id, "catalogNumber", v)} />
                        </div>

                        <FieldInput label="Composer" value={singleSelected.draft.composer} modified={diff.has("composer")} onChange={(v) => updateSingleField(singleSelected.id, "composer", v)} />
                        <FieldInput label="Comment" value={singleSelected.draft.comment} modified={diff.has("comment")} onChange={(v) => updateSingleField(singleSelected.id, "comment", v)} />

                        <div style={{ borderTop: "1px solid var(--hairline)", paddingTop: 10, fontSize: 11, color: "var(--text-ter)" }}>
                          <div style={{ color: "var(--text-sec)", fontWeight: 500, wordBreak: "break-all" }}>{singleSelected.fileName}</div>
                          <div style={{ marginTop: 4 }}>
                            {singleSelected.format} · {formatDuration(singleSelected.properties.duration)}
                            {singleSelected.properties.bitrateKbps > 0 ? ` · ${singleSelected.properties.bitrateKbps} kbps` : ""}
                            {singleSelected.properties.sampleRateHz > 0 ? ` · ${(singleSelected.properties.sampleRateHz / 1000).toFixed(1)} kHz` : ""}
                            {singleSelected.properties.fileSizeBytes > 0 ? ` · ${formatBytes(singleSelected.properties.fileSizeBytes)}` : ""}
                          </div>
                          {singleSelected.saveError && (
                            <div style={{ color: "var(--danger)", marginTop: 4 }}>Error: {singleSelected.saveError}</div>
                          )}
                        </div>
                      </>
                    );
                  })()}
                </>
              ) : selectedTracks.length > 1 ? (
                <>
                  <div>
                    <div style={{ fontSize: 14, fontWeight: 600 }}>Batch Edit</div>
                    <div style={{ fontSize: 12, color: "var(--text-sec)" }}>Selected tracks: {selectedTracks.length}</div>
                  </div>
                  <div style={{ display: "flex", gap: 6 }}>
                    <button className="btn btn-primary" style={{ flex: 1 }} onClick={() => startAutoTag(true)}>
                      <Sparkles size={13} /> Lookup Selected
                    </button>
                  </div>
                  <div style={{ display: "flex", gap: 6 }}>
                    <button className="btn" style={{ flex: 1 }} onClick={openCoverGallery}>
                      <ImagePlus size={13} /> Cover
                    </button>
                    <button className="btn" style={{ flex: 1 }} onClick={() => pickArtworkFile(selectedIds)}>
                      <FolderOpen size={13} /> From Disk
                    </button>
                  </div>
                  <div className="menu-sep" />
                  <BatchField label="Artist" field="artist" tracks={selectedTracks} onChange={updateBatchField} />
                  <BatchField label="Album" field="album" tracks={selectedTracks} onChange={updateBatchField} />
                  <BatchField label="Album Artist" field="albumArtist" tracks={selectedTracks} onChange={updateBatchField} />
                  <div className="grid-2">
                    <BatchField label="Year" field="year" tracks={selectedTracks} onChange={updateBatchField} />
                    <BatchField label="Genre" field="genre" tracks={selectedTracks} onChange={updateBatchField} />
                  </div>
                  <BatchField label="Comment" field="comment" tracks={selectedTracks} onChange={updateBatchField} />
                </>
              ) : (
                <div style={{ flex: 1, display: "flex", flexDirection: "column", alignItems: "center", justifyContent: "center", gap: 8, color: "var(--text-ter)", textAlign: "center" }}>
                  <Tag size={28} />
                  <div style={{ color: "var(--text-sec)", fontWeight: 500 }}>Select a Track</div>
                  <div style={{ fontSize: 11.5 }}>Click a track or select multiple with Ctrl / Shift</div>
                </div>
              )}
            </aside>
          )}
        </main>
      )}

      {/* Audition Bar with Interactive Waveform */}
      <WaveformPlayerBar
        track={
          playingTrack
            ? {
                id: playingTrack.id,
                path: playingTrack.path,
                title: playingTrack.draft.title || playingTrack.fileBaseName,
                artist: playingTrack.draft.artist || "Unknown Artist",
                duration: playingTrack.properties.duration,
                fileSizeBytes: playingTrack.properties.fileSizeBytes,
                artworkDataUrl: playingTrack.draft.artwork?.dataUrl ?? null,
              }
            : null
        }
        isCurrentLoaded={playingTrack !== null && playingId === playingTrack.id}
        isPlaying={isPlaying}
        currentTime={currentTime}
        duration={duration}
        volume={volume}
        isMuted={isMuted}
        canPrevious={canPlayPrevious}
        canNext={canPlayNext}
        trackCount={tracks.length}
        modifiedCount={modifiedCount}
        toast={toast}
        accentColor={accentHex}
        onTogglePlay={() => {
          if (playingTrack) togglePlay(playingTrack);
        }}
        onPrevious={() => playAdjacentTrack(-1)}
        onNext={() => playAdjacentTrack(1)}
        onSeek={seekActiveTrack}
        onVolumeChange={handleVolumeChange}
        onToggleMute={handleToggleMute}
        onRevealTrack={revealTrackInList}
      />

      {/* Drag Overlay */}
      {isDragOver && tracks.length > 0 && (
        <div className="drop-overlay">
          <div className="drop-overlay-box">
            <Plus size={36} color="var(--accent)" />
            <span>Drop files or folders to add them to the list</span>
          </div>
        </div>
      )}

      {isImporting && (
        <div className="drop-overlay">
          <div className="drop-overlay-box" style={{ flexDirection: "row", gap: 12, padding: "14px 22px", borderWidth: 1 }}>
            <Loader2 size={18} className="spin" color="var(--accent)" />
            <span style={{ fontSize: 13.5 }}>Loading audio files…</span>
          </div>
        </div>
      )}

      {/* Cover Gallery Modal */}
      {showCoverModal && (
        <div className="modal-backdrop" onClick={() => setShowCoverModal(false)}>
          <div className="modal-card" style={{ height: 540 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ padding: 16, display: "flex", justifyContent: "space-between", alignItems: "center", borderBottom: "1px solid var(--hairline)" }}>
              <div>
                <div style={{ fontSize: 15, fontWeight: 600 }}>HD Cover Art Search</div>
                <div style={{ fontSize: 12, color: "var(--text-sec)" }}>Click a cover to apply</div>
              </div>
              <button className="btn" onClick={() => setShowCoverModal(false)}>Done</button>
            </div>
            <div style={{ padding: "12px 16px", display: "flex", gap: 8, borderBottom: "1px solid var(--hairline)" }}>
              <input
                className="field-input"
                placeholder="Artist, album, or track…"
                value={coverQuery}
                onChange={(e) => setCoverQuery(e.target.value)}
                onKeyDown={(e) => { if (e.key === "Enter") runCoverSearch(coverQuery); }}
              />
              <button className="btn btn-primary" onClick={() => runCoverSearch(coverQuery)} disabled={coverLoading}>
                Search
              </button>
            </div>
            {coverLoading ? (
              <div style={{ flex: 1, display: "flex", alignItems: "center", justifyContent: "center", gap: 10, color: "var(--text-sec)" }}>
                <Loader2 size={18} className="spin" /> Searching iTunes & Deezer…
              </div>
            ) : (
              <div className="cover-grid">
                {coverResults.map((opt) => (
                  <button key={opt.id} className="cover-tile" onClick={() => applyCoverOption(opt)}>
                    <img src={opt.thumbnailUrl} alt={opt.title} />
                    <div className="cell-ellipsis" style={{ fontSize: 11.5, fontWeight: 500 }}>{opt.title}</div>
                    <div style={{ display: "flex", justifyContent: "space-between", fontSize: 10.5, color: "var(--text-sec)" }}>
                      <span className="cell-ellipsis">{opt.subtitle}</span>
                      <span>{opt.source}</span>
                    </div>
                  </button>
                ))}
              </div>
            )}
          </div>
        </div>
      )}

      {/* Filename / Path -> Tags Modal */}
      {showFilenameModal && (
        <FilenameToTagsModal
          tracks={tracks}
          selectedTracks={selectedTracks}
          onApply={applyFilenameUpdates}
          onClose={() => setShowFilenameModal(false)}
        />
      )}

      {/* Batch Find & Replace + Transform Modal */}
      {showFindReplaceModal && (
        <FindReplaceModal
          tracks={tracks}
          selectedTracks={selectedTracks}
          onApply={applyFindReplaceUpdates}
          onClose={() => setShowFindReplaceModal(false)}
        />
      )}

      {/* Organize / Move to Folders Modal */}
      {showOrganizeModal && (
        <OrganizeFilesModal
          tracks={tracks}
          selectedTracks={selectedTracks}
          openedFolders={openedFolders}
          isFileOpBusy={isFileOpBusy}
          onBeginOrganize={() => tryBeginFileOp("organizing")}
          onEndOrganize={() => endFileOp("organizing")}
          onBeforeMove={handleBeforeOrganizeMove}
          onExecuted={handleOrganizeExecuted}
          onClose={() => setShowOrganizeModal(false)}
        />
      )}

      {/* Export Tracklist Modal */}
      {showExportModal && (
        <ExportTracklistModal
          tracks={tracks}
          selectedTracks={selectedTracks}
          onNotify={notify}
          onClose={() => setShowExportModal(false)}
        />
      )}

      {/* Rename Files Modal */}
      {showRenameModal && (
        <div className="modal-backdrop" onClick={() => setShowRenameModal(false)}>
          <div className="modal-card" style={{ width: 560, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontSize: 15, fontWeight: 600 }}>Rename Files from Tags</div>
            <div style={{ fontSize: 11.5, color: "var(--text-sec)" }}>
              Pattern (variables: {"{track}"}, {"{artist}"}, {"{title}"}, {"{album}"}, {"{year}"})
            </div>
            <input className="field-input" value={renameTemplate} onChange={(e) => setRenameTemplate(e.target.value)} />
            {selectedIds.size > 0 && (
              <label className="settings-row" style={{ padding: 0 }}>
                <span>Selected only ({selectedIds.size})</span>
                <input type="checkbox" checked={renameOnlySelected} onChange={(e) => setRenameOnlySelected(e.target.checked)} />
              </label>
            )}
            <div style={{ maxHeight: 190, overflowY: "auto", display: "flex", flexDirection: "column", gap: 5 }}>
              {(renameOnlySelected && selectedIds.size > 0 ? selectedTracks : tracks).slice(0, 8).map((t) => (
                <div key={t.id} style={{ padding: 7, borderRadius: 7, background: "var(--surface)", fontSize: 11 }}>
                  <div style={{ color: "var(--text-sec)" }}>{t.fileName}</div>
                  <div style={{ color: "var(--success)", fontWeight: 500 }}>→ {buildProposedFileName(t, renameTemplate)}</div>
                </div>
              ))}
            </div>
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
              <button className="btn" onClick={() => setShowRenameModal(false)} disabled={isFileOpBusy}>Cancel</button>
              <button className="btn btn-primary" onClick={applyRenameFiles} disabled={isFileOpBusy}>Rename</button>
            </div>
          </div>
        </div>
      )}

      {/* Unsaved Changes Confirmation Modal */}
      {unsavedPrompt && (
        <div className="modal-backdrop" onClick={() => { if (!promptSaving) setUnsavedPrompt(null); }}>
          <div className="modal-card" style={{ width: 430, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontSize: 15, fontWeight: 600 }}>
              {unsavedPrompt.action === "close"
                ? "Save changes before closing?"
                : "Save changes before clearing the list?"}
            </div>
            <div style={{ fontSize: 12.5, color: "var(--text-sec)", lineHeight: 1.45 }}>
              You have unsaved tag changes in {unsavedPrompt.count}{" "}
              {unsavedPrompt.count === 1 ? "track" : "tracks"}. If you discard them, those edits will be lost.
            </div>
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8, marginTop: 4 }}>
              <button
                className="btn"
                disabled={promptSaving}
                onClick={() => setUnsavedPrompt(null)}
              >
                Cancel
              </button>
              <button
                className="btn"
                style={{ color: "var(--danger)", borderColor: "var(--danger)" }}
                disabled={promptSaving}
                onClick={handleUnsavedDiscard}
              >
                Discard
              </button>
              <button
                className="btn btn-primary"
                disabled={promptSaving}
                onClick={handleUnsavedSave}
              >
                {promptSaving ? <Loader2 size={13} className="spin" /> : null}
                Save
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Custom Search Query Modal */}
      {customQueryModal && (
        <div className="modal-backdrop" onClick={() => setCustomQueryModal(null)}>
          <div className="modal-card" style={{ width: 420, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ fontSize: 14.5, fontWeight: 600 }}>Refine Search Query</div>
            <input
              className="field-input"
              autoFocus
              value={customQueryModal.query}
              onChange={(e) => setCustomQueryModal({ ...customQueryModal, query: e.target.value })}
              onKeyDown={(e) => {
                if (e.key === "Enter") {
                  const m = customQueryModal;
                  setCustomQueryModal(null);
                  lookupSingle(m.id, m.query);
                }
              }}
            />
            <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
              <button className="btn" onClick={() => setCustomQueryModal(null)}>Cancel</button>
              <button
                className="btn btn-primary"
                onClick={() => {
                  const m = customQueryModal;
                  setCustomQueryModal(null);
                  lookupSingle(m.id, m.query);
                }}
              >
                Search
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

function FieldInput({
  label,
  value,
  modified,
  onChange,
}: {
  label: string;
  value: string;
  modified: boolean;
  onChange: (val: string) => void;
}) {
  return (
    <div className="field-group">
      <div className={`field-label ${modified ? "modified" : ""}`}>
        <span>{label}</span>
        {modified && <span style={{ width: 5, height: 5, borderRadius: 99, background: "var(--accent)" }} />}
      </div>
      <input className={`field-input ${modified ? "modified" : ""}`} value={value} onChange={(e) => onChange(e.target.value)} />
    </div>
  );
}

function BatchField({
  label,
  field,
  tracks,
  onChange,
}: {
  label: string;
  field: EditableField;
  tracks: TrackState[];
  onChange: (field: EditableField, val: string) => void;
}) {
  const unique = new Set(tracks.map((t) => t.draft[field]));
  const mixed = unique.size > 1;
  const val = mixed ? "" : [...unique][0] ?? "";
  return (
    <div className="field-group">
      <div className="field-label">{label}</div>
      <input
        className="field-input"
        placeholder={mixed ? "Mixed values" : ""}
        value={val}
        onChange={(e) => onChange(field, e.target.value)}
      />
    </div>
  );
}
