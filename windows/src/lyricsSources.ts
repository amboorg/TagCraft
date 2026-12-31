// Which services are asked for lyrics, the counterpart of LyricsSources.swift

export interface LyricsSources {
  useLrclib: boolean;
  useKaralyr: boolean;
  useLyricsOvh: boolean;
  /** As typed; only used when `normalizedEndpoint` accepts it */
  customUrl: string;
}

export const DEFAULT_LYRICS_SOURCES: LyricsSources = {
  useLrclib: true,
  useKaralyr: false,
  useLyricsOvh: true,
  customUrl: "",
};

export const LYRICS_SOURCES_KEY = "tagcraft.lyrics.sources";

/** An `http` or `https` address without trailing slashes; `null` for anything else */
export function normalizedEndpoint(text: string): string | null {
  const address = text.trim().replace(/\/+$/, "");
  if (/\s/.test(address) || !/^https?:\/\//i.test(address)) return null;
  try {
    const url = new URL(address);
    return url.hostname && !url.search && !url.hash && !url.username && !url.password ? address : null;
  } catch {
    return null;
  }
}

export function isCustomUrlInvalid(sources: LyricsSources): boolean {
  return sources.customUrl.trim() !== "" && normalizedEndpoint(sources.customUrl) === null;
}

export function hasLyricsSource(sources: LyricsSources): boolean {
  return (
    sources.useLrclib || sources.useKaralyr || sources.useLyricsOvh || normalizedEndpoint(sources.customUrl) !== null
  );
}

/** Changes exactly when other services are asked */
export function sourcesSignature(sources: LyricsSources): string {
  const { useLrclib, useKaralyr, useLyricsOvh, customUrl } = sources;
  return `${useLrclib} ${useKaralyr} ${useLyricsOvh} ${normalizedEndpoint(customUrl) ?? ""}`;
}

export function parseLyricsSources(stored: string | null): LyricsSources {
  const sources = { ...DEFAULT_LYRICS_SOURCES };
  try {
    const saved = JSON.parse(stored ?? "{}") as Record<string, unknown>;
    for (const key of ["useLrclib", "useKaralyr", "useLyricsOvh"] as const) {
      if (typeof saved?.[key] === "boolean") sources[key] = saved[key] as boolean;
    }
    if (typeof saved?.customUrl === "string") sources.customUrl = saved.customUrl;
  } catch {
    // Damaged settings are replaced by the defaults
  }
  return sources;
}
