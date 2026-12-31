import { convertFileSrc } from "@tauri-apps/api/core";

const CANONICAL_BUCKETS = 320;
const MAX_CACHE_ENTRIES = 160;

/** The browser decodes a file only as a whole: 20 minutes of stereo already take about 450 MB */
export const MAX_WAVEFORM_SECONDS = 20 * 60;
export const MAX_WAVEFORM_BYTES = 300 * 1024 * 1024;

export function canDecodeWaveform(fileSizeBytes: number, duration: number): boolean {
  return duration > 0 && duration <= MAX_WAVEFORM_SECONDS && fileSizeBytes <= MAX_WAVEFORM_BYTES;
}

const peakCache = new Map<string, Float32Array>();
const inFlight = new Map<string, Promise<Float32Array | null>>();

let sharedAudioCtx: AudioContext | null = null;

function getAudioContext(): AudioContext | null {
  if (typeof window === "undefined") return null;
  const Ctor =
    window.AudioContext ||
    (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
  if (!Ctor) return null;
  if (!sharedAudioCtx || sharedAudioCtx.state === "closed") {
    sharedAudioCtx = new Ctor();
  }
  return sharedAudioCtx;
}

export function waveformCacheKey(path: string, fileSizeBytes: number, duration: number): string {
  return `${path}|${fileSizeBytes}|${Math.round(duration * 10)}`;
}

export function getCachedWaveform(key: string): Float32Array | null {
  const hit = peakCache.get(key);
  if (!hit) return null;
  // Refresh LRU order
  peakCache.delete(key);
  peakCache.set(key, hit);
  return hit;
}

function storeWaveform(key: string, peaks: Float32Array) {
  if (peakCache.has(key)) {
    peakCache.delete(key);
  } else if (peakCache.size >= MAX_CACHE_ENTRIES) {
    const oldestKey = peakCache.keys().next().value;
    if (oldestKey !== undefined) {
      peakCache.delete(oldestKey);
    }
  }
  peakCache.set(key, peaks);
}

export function loadWaveformPeaks(
  path: string,
  fileSizeBytes: number,
  duration: number
): Promise<Float32Array | null> {
  // Without peaks the bar shows a plain placeholder that can still be used for seeking
  if (!canDecodeWaveform(fileSizeBytes, duration)) return Promise.resolve(null);

  const key = waveformCacheKey(path, fileSizeBytes, duration);
  const cached = getCachedWaveform(key);
  if (cached) return Promise.resolve(cached);

  const pending = inFlight.get(key);
  if (pending) return pending;

  const task = (async (): Promise<Float32Array | null> => {
    try {
      const ctx = getAudioContext();
      if (!ctx) return null;

      const url = convertFileSrc(path);
      const res = await fetch(url);
      if (!res.ok) return null;

      const arrayBuffer = await res.arrayBuffer();
      const audioBuffer = await ctx.decodeAudioData(arrayBuffer);
      const peaks = computePeaksFromBuffer(audioBuffer, CANONICAL_BUCKETS);
      if (peaks) {
        storeWaveform(key, peaks);
      }
      return peaks;
    } catch {
      return null;
    } finally {
      inFlight.delete(key);
    }
  })();

  inFlight.set(key, task);
  return task;
}

function computePeaksFromBuffer(buffer: AudioBuffer, bucketCount: number): Float32Array | null {
  const totalFrames = buffer.length;
  const channelCount = buffer.numberOfChannels;
  if (totalFrames <= 0 || channelCount <= 0 || bucketCount <= 0) return null;

  const channels: Float32Array[] = [];
  for (let ch = 0; ch < channelCount; ch++) {
    channels.push(buffer.getChannelData(ch));
  }

  const framesPerBucket = Math.max(1, Math.floor(totalFrames / bucketCount));
  const stride = Math.max(1, Math.floor(framesPerBucket / 256));

  const raw = new Float32Array(bucketCount);
  for (let b = 0; b < bucketCount; b++) {
    const start = Math.floor((b * totalFrames) / bucketCount);
    const end = Math.min(totalFrames, Math.floor(((b + 1) * totalFrames) / bucketCount));
    let maxAbs = 0;
    let sumSq = 0;
    let count = 0;

    for (let i = start; i < end; i += stride) {
      let sampleAbs = 0;
      for (let ch = 0; ch < channelCount; ch++) {
        const v = Math.abs(channels[ch][i]);
        if (v > sampleAbs) sampleAbs = v;
      }
      if (sampleAbs > maxAbs) maxAbs = sampleAbs;
      sumSq += sampleAbs * sampleAbs;
      count++;
    }

    const rms = count > 0 ? Math.sqrt(sumSq / count) : 0;
    raw[b] = 0.45 * maxAbs + 0.55 * rms;
  }

  const sorted = Array.from(raw).sort((a, b) => a - b);
  const p98Idx = Math.min(bucketCount - 1, Math.max(0, Math.floor(bucketCount * 0.98)));
  const reference = Math.max(sorted[p98Idx], 0.001);

  const normalized = new Float32Array(bucketCount);
  for (let i = 0; i < bucketCount; i++) {
    const n = Math.min(1, Math.max(0, raw[i] / reference));
    const shaped = Math.pow(n, 0.72);
    normalized[i] = Math.max(0.08, Math.min(1, shaped));
  }
  return normalized;
}

export function resamplePeaks(peaks: Float32Array | null, barCount: number): Float32Array {
  const out = new Float32Array(barCount);
  if (!peaks || peaks.length === 0) {
    out.fill(0.14);
    return out;
  }
  if (peaks.length === barCount) return peaks;

  const scale = peaks.length / barCount;
  for (let i = 0; i < barCount; i++) {
    const start = Math.floor(i * scale);
    const end = Math.max(start + 1, Math.min(peaks.length, Math.floor((i + 1) * scale)));
    let maxVal = 0;
    for (let j = start; j < end; j++) {
      if (peaks[j] > maxVal) maxVal = peaks[j];
    }
    out[i] = maxVal;
  }
  return out;
}
