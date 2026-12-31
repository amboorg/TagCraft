import { useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { ArrowLeft, Loader2, Tag } from "lucide-react";
import { tr, trError } from "../i18n/i18n";
import { assignImport, type ImportAnswer, type ImportRelease } from "../importLogic";
import { lyricsInput } from "../lyricsLogic";
import type { ArtworkPayload, TrackState } from "../types";

/** Tags from a Bandcamp link. Nothing changes until "Apply to Tags", and nothing is written until Save. */
export function ImportUrlModal({
  targets,
  defaultOverwrite,
  defaultArtwork,
  onApply,
  onClose,
}: {
  targets: TrackState[];
  defaultOverwrite: boolean;
  defaultArtwork: boolean;
  onApply: (
    release: ImportRelease,
    matches: Record<string, number>,
    artwork: ArtworkPayload | null,
    overwrite: boolean
  ) => void;
  onClose: () => void;
}) {
  const [link, setLink] = useState("");
  const [release, setRelease] = useState<ImportRelease | null>(null);
  const [artwork, setArtwork] = useState<ArtworkPayload | null>(null);
  const [matches, setMatches] = useState<Record<string, number>>({});
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);
  const [overwrite, setOverwrite] = useState(defaultOverwrite);
  const [includeArtwork, setIncludeArtwork] = useState(defaultArtwork);
  const requestRef = useRef(0);

  const count = Object.keys(matches).length;

  const load = async () => {
    const request = ++requestRef.current;
    const current = () => requestRef.current === request;
    setRelease(null);
    setArtwork(null);
    setMatches({});
    setError(null);
    setLoading(true);
    try {
      const found = await invoke<ImportAnswer>("load_bandcamp", { url: link, inputs: targets.map(lyricsInput) });
      if (!current()) return;
      setRelease(found.release);
      setMatches(found.matches);
      // The uploaded file first, the size named on the page when that one is missing
      for (const url of [found.release.originalImageUrl, found.release.imageUrl]) {
        if (!url) continue;
        const art = await invoke<ArtworkPayload | null>("fetch_artwork_url", { url });
        if (!current()) return;
        if (art) {
          setArtwork(art);
          break;
        }
      }
    } catch (e) {
      if (current()) setError(trError(e));
    }
    if (current()) setLoading(false);
  };

  return (
    <div className="modal-backdrop" onClick={onClose}>
      <div className="modal-card" style={{ width: 660, padding: 18, gap: 12 }} onClick={(e) => e.stopPropagation()}>
        <div>
          <div style={{ fontSize: 15.5, fontWeight: 600 }}>{tr("Import from URL")}</div>
          <div style={{ fontSize: 11.5, color: "var(--text-sec)", marginTop: 2 }}>
            {tr("A Bandcamp album or track link. Tags change on disk only after you Save.")}
          </div>
        </div>

        <form
          style={{ display: "flex", gap: 8, alignItems: "center" }}
          onSubmit={(e) => {
            e.preventDefault();
            void load();
          }}
        >
          <input
            className="field-input"
            style={{ flex: 1 }}
            autoFocus
            spellCheck={false}
            placeholder="https://artist.bandcamp.com/album/…"
            value={link}
            onChange={(e) => setLink(e.target.value)}
          />
          <button type="submit" className="btn" disabled={loading || !link.trim()}>{tr("Load")}</button>
          {loading && <Loader2 size={14} className="spin" />}
        </form>

        {error && <div className="lyrics-note" style={{ color: "var(--danger)" }}>{error}</div>}

        {release && (
          <>
            <div style={{ display: "flex", gap: 12, alignItems: "center" }}>
              {artwork && <img src={artwork.dataUrl} alt="" width={64} height={64} style={{ borderRadius: 6 }} />}
              <div>
                <div style={{ fontWeight: 600 }}>{release.album || release.tracks[0].title}</div>
                <div style={{ fontSize: 12 }}>{release.artist}</div>
                <div className="lyrics-note">{[release.year, release.genre].filter(Boolean).join(" · ")}</div>
              </div>
            </div>

            <div className="preview-list" style={{ height: 260 }}>
              {targets.map((track) => (
                <div key={track.id} className="preview-row import-row">
                  <span className="lyrics-candidate-name">{track.fileName}</span>
                  <ArrowLeft size={11} />
                  <select
                    className="field-input"
                    style={{ width: 300 }}
                    aria-label={track.fileName}
                    value={matches[track.id] ?? -1}
                    onChange={(e) => setMatches(assignImport(matches, track.id, Number(e.target.value)))}
                  >
                    <option value={-1}>—</option>
                    {release.tracks.map((t, index) => (
                      <option key={index} value={index}>{t.number > 0 ? `${t.number}. ${t.title}` : t.title}</option>
                    ))}
                  </select>
                </div>
              ))}
            </div>

            <div style={{ display: "flex", gap: 16, fontSize: 12 }}>
              <label style={{ display: "flex", alignItems: "center", gap: 6 }}>
                <input type="checkbox" checked={overwrite} onChange={(e) => setOverwrite(e.target.checked)} />
                {tr("Overwrite existing tags")}
              </label>
              <label style={{ display: "flex", alignItems: "center", gap: 6 }}>
                <input
                  type="checkbox"
                  checked={includeArtwork && artwork !== null}
                  disabled={artwork === null}
                  onChange={(e) => setIncludeArtwork(e.target.checked)}
                />
                {tr("Cover art")}
              </label>
            </div>
          </>
        )}

        <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
          <button className="btn" onClick={onClose}>{tr("Done")}</button>
          {release && (
            <button
              className="btn btn-primary"
              disabled={count === 0 || loading}
              onClick={() => {
                onApply(release, matches, includeArtwork ? artwork : null, overwrite);
                onClose();
              }}
            >
              <Tag size={13} /> {tr("Apply to Tags (%lld)", count)}
            </button>
          )}
        </div>
      </div>
    </div>
  );
}
