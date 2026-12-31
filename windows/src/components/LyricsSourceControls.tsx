import { tr } from "../i18n/i18n";
import { isCustomUrlInvalid, type LyricsSources } from "../lyricsSources";

// Shared by the Fetch Lyrics window and the settings popover

const SERVICES = [
  { key: "useLrclib", title: "LRCLIB" },
  { key: "useKaralyr", title: "Karalyr" },
  { key: "useLyricsOvh", title: "Lyrics.ovh" },
] as const;

export function LyricsSourceToggles({
  sources,
  onChange,
}: {
  sources: LyricsSources;
  onChange: (next: LyricsSources) => void;
}) {
  return (
    <>
      {SERVICES.map(({ key, title }) => (
        <label key={key} style={{ display: "flex", alignItems: "center", gap: 6 }}>
          <input type="checkbox" checked={sources[key]} onChange={(e) => onChange({ ...sources, [key]: e.target.checked })} />
          {title}
        </label>
      ))}
    </>
  );
}

export function LyricsEndpointField({
  sources,
  onChange,
}: {
  sources: LyricsSources;
  onChange: (next: LyricsSources) => void;
}) {
  const invalid = isCustomUrlInvalid(sources);
  return (
    <label className="field-group">
      <span className="lyrics-note">{tr("Custom lyrics server (LRCLIB-compatible)")}</span>
      <input
        className="field-input"
        type="url"
        spellCheck={false}
        placeholder="https://lyrics.example.com"
        value={sources.customUrl}
        onChange={(e) => onChange({ ...sources, customUrl: e.target.value })}
      />
      <span className="lyrics-note" style={invalid ? { color: "var(--danger)" } : undefined}>
        {invalid ? tr("Enter an address that starts with http:// or https://") : tr("Asked first when set")}
      </span>
    </label>
  );
}
