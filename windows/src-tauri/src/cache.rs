use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use once_cell::sync::Lazy;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

pub const DEFAULT_TTL_SECS: u64 = 14 * 24 * 3600; // 14 days
pub const DEFAULT_MAX_ENTRIES: usize = 500;
pub const DEFAULT_MAX_BYTES: u64 = 50 * 1024 * 1024; // 50 MB

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LookupCacheStats {
    pub entry_count: usize,
    pub total_bytes: u64,
}

#[derive(Debug, Serialize, Deserialize)]
struct CacheEnvelope {
    key: String,
    created_at: u64,
    last_accessed_at: u64,
    payload: String,
}

pub struct LookupCache {
    dir: PathBuf,
    ttl_secs: u64,
    max_entries: usize,
    max_bytes: u64,
}

static SHARED_CACHE: Lazy<LookupCache> = Lazy::new(|| {
    LookupCache::new(
        default_cache_dir(),
        DEFAULT_TTL_SECS,
        DEFAULT_MAX_ENTRIES,
        DEFAULT_MAX_BYTES,
    )
});

pub fn shared() -> &'static LookupCache {
    &SHARED_CACHE
}

fn default_cache_dir() -> PathBuf {
    #[cfg(target_os = "windows")]
    {
        if let Some(local) = std::env::var_os("LOCALAPPDATA") {
            return PathBuf::from(local)
                .join("com.amboorg.tagcraft")
                .join("LookupCache");
        }
    }
    #[cfg(target_os = "macos")]
    {
        if let Some(home) = std::env::var_os("HOME") {
            return PathBuf::from(home)
                .join("Library")
                .join("Caches")
                .join("com.amboorg.TagCraft")
                .join("LookupCache");
        }
    }
    if let Some(xdg) = std::env::var_os("XDG_CACHE_HOME") {
        return PathBuf::from(xdg)
            .join("com.amboorg.tagcraft")
            .join("LookupCache");
    }
    if let Some(home) = std::env::var_os("HOME") {
        return PathBuf::from(home)
            .join(".cache")
            .join("com.amboorg.tagcraft")
            .join("LookupCache");
    }
    std::env::temp_dir()
        .join("com.amboorg.tagcraft")
        .join("LookupCache")
}

fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// Deterministic 128-bit FNV-1a-style pair hash (zero extra dependencies) for filesystem-safe cache filenames.
fn hash_key_hex(key: &str) -> String {
    let mut h1: u64 = 0xcbf29ce484222325;
    let mut h2: u64 = 0x84222325cbf29ce4;
    for &b in key.as_bytes() {
        h1 ^= u64::from(b);
        h1 = h1.wrapping_mul(0x100000001b3);
        h2 = h2.wrapping_mul(0x100000001b3);
        h2 ^= u64::from(b).wrapping_add(0x9e);
    }
    format!("{:016x}{:016x}", h1, h2)
}

pub fn make_key(provider: &str, kind: &str, parts: &[&str]) -> String {
    let mut segments = Vec::with_capacity(parts.len() + 2);
    segments.push(provider.trim().to_lowercase());
    segments.push(kind.trim().to_lowercase());
    for part in parts {
        let collapsed = part
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
            .to_lowercase();
        segments.push(collapsed);
    }
    segments.join("|")
}

impl LookupCache {
    pub fn new(dir: PathBuf, ttl_secs: u64, max_entries: usize, max_bytes: u64) -> Self {
        Self {
            dir,
            ttl_secs: ttl_secs.max(1),
            max_entries: max_entries.max(1),
            max_bytes: max_bytes.max(1024),
        }
    }

    pub fn file_path_for_key(&self, key: &str) -> PathBuf {
        self.dir.join(format!("{}.json", hash_key_hex(key)))
    }

    pub fn get(&self, key: &str) -> Option<String> {
        self.get_at(key, now_unix_secs())
    }

    pub fn get_at(&self, key: &str, now_secs: u64) -> Option<String> {
        let path = self.file_path_for_key(key);
        let raw = fs::read_to_string(&path).ok()?;
        let mut env: CacheEnvelope = serde_json::from_str(&raw).ok()?;

        if now_secs.saturating_sub(env.created_at) > self.ttl_secs {
            let _ = fs::remove_file(&path);
            return None;
        }

        if now_secs.saturating_sub(env.last_accessed_at) > 60 {
            env.last_accessed_at = now_secs;
            if let Ok(encoded) = serde_json::to_string(&env) {
                let _ = self.atomic_write(&path, encoded.as_bytes());
            }
        }

        Some(env.payload)
    }

    pub fn set(&self, key: &str, payload: &str) {
        self.set_at(key, payload, now_unix_secs());
    }

    pub fn set_at(&self, key: &str, payload: &str, now_secs: u64) {
        if key.is_empty() {
            return;
        }
        if fs::create_dir_all(&self.dir).is_err() {
            return;
        }
        let env = CacheEnvelope {
            key: key.to_string(),
            created_at: now_secs,
            last_accessed_at: now_secs,
            payload: payload.to_string(),
        };
        let Ok(encoded) = serde_json::to_string(&env) else {
            return;
        };
        let path = self.file_path_for_key(key);
        let _ = self.atomic_write(&path, encoded.as_bytes());

        // Opportunistic prune when small limit (tests) or roughly 1 in 16 writes
        if self.max_entries <= 32 || (now_secs ^ (key.len() as u64)) % 16 == 0 {
            self.prune_at(now_secs);
        }
    }

    pub fn prune_at(&self, now_secs: u64) {
        let Ok(read_dir) = fs::read_dir(&self.dir) else {
            return;
        };

        struct EntryMeta {
            path: PathBuf,
            last_accessed_at: u64,
            size: u64,
        }

        let mut valid: Vec<EntryMeta> = Vec::new();
        for entry in read_dir.flatten() {
            let path = entry.path();
            if path.extension().and_then(|e| e.to_str()) != Some("json") {
                continue;
            }
            let size = entry.metadata().map(|m| m.len()).unwrap_or(0);
            let Ok(raw) = fs::read_to_string(&path) else {
                let _ = fs::remove_file(&path);
                continue;
            };
            let Ok(env) = serde_json::from_str::<CacheEnvelope>(&raw) else {
                let _ = fs::remove_file(&path);
                continue;
            };
            if now_secs.saturating_sub(env.created_at) > self.ttl_secs {
                let _ = fs::remove_file(&path);
                continue;
            }
            valid.push(EntryMeta {
                path,
                last_accessed_at: env.last_accessed_at,
                size,
            });
        }

        let mut total_bytes: u64 = valid.iter().map(|v| v.size).sum();
        if valid.len() <= self.max_entries && total_bytes <= self.max_bytes {
            return;
        }

        valid.sort_by_key(|v| v.last_accessed_at);
        let mut remaining = valid.len();
        for item in valid {
            if remaining <= self.max_entries && total_bytes <= self.max_bytes {
                break;
            }
            let _ = fs::remove_file(&item.path);
            remaining = remaining.saturating_sub(1);
            total_bytes = total_bytes.saturating_sub(item.size);
        }
    }

    pub fn clear(&self) -> usize {
        let Ok(read_dir) = fs::read_dir(&self.dir) else {
            return 0;
        };
        let mut removed = 0usize;
        for entry in read_dir.flatten() {
            let path = entry.path();
            let ext = path.extension().and_then(|e| e.to_str());
            if ext == Some("json") || ext == Some("tmp") {
                if fs::remove_file(&path).is_ok() && ext == Some("json") {
                    removed += 1;
                }
            }
        }
        removed
    }

    pub fn stats(&self) -> LookupCacheStats {
        let Ok(read_dir) = fs::read_dir(&self.dir) else {
            return LookupCacheStats {
                entry_count: 0,
                total_bytes: 0,
            };
        };
        let mut count = 0usize;
        let mut bytes = 0u64;
        for entry in read_dir.flatten() {
            let path = entry.path();
            if path.extension().and_then(|e| e.to_str()) == Some("json") {
                count += 1;
                bytes += entry.metadata().map(|m| m.len()).unwrap_or(0);
            }
        }
        LookupCacheStats {
            entry_count: count,
            total_bytes: bytes,
        }
    }

    fn atomic_write(&self, dest: &Path, bytes: &[u8]) -> std::io::Result<()> {
        let tmp_name = format!(".{}.tmp", Uuid::new_v4());
        let tmp_path = self.dir.join(tmp_name);
        if let Err(e) = fs::write(&tmp_path, bytes) {
            let _ = fs::remove_file(&tmp_path);
            return Err(e);
        }
        // On Windows, fs::rename fails if dest already exists; remove first or replace
        #[cfg(windows)]
        {
            if dest.exists() {
                let _ = fs::remove_file(dest);
            }
        }
        if let Err(e) = fs::rename(&tmp_path, dest) {
            let _ = fs::remove_file(&tmp_path);
            return Err(e);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_cache(ttl: u64, max_entries: usize) -> (PathBuf, LookupCache) {
        let dir = std::env::temp_dir().join(format!("tagcraft-cache-test-{}", Uuid::new_v4()));
        let cache = LookupCache::new(dir.clone(), ttl, max_entries, DEFAULT_MAX_BYTES);
        (dir, cache)
    }

    #[test]
    fn cache_hit_miss_and_key_normalization() {
        let (dir, cache) = temp_cache(3600, 100);
        let k1 = make_key("MusicBrainz", "Release-Search", &["  Daft   Punk ", "Random Access Memories"]);
        let k2 = make_key("musicbrainz", "release-search", &["daft punk", "random   access   memories"]);
        assert_eq!(k1, k2);
        assert!(cache.get_at(&k1, 1000).is_none());

        cache.set_at(&k1, r#"{"releases":[]}"#, 1000);
        assert_eq!(cache.get_at(&k2, 1010).as_deref(), Some(r#"{"releases":[]}"#));
        assert_eq!(cache.stats().entry_count, 1);

        assert_eq!(cache.clear(), 1);
        assert_eq!(cache.stats().entry_count, 0);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn cache_respects_ttl_and_lru_eviction() {
        let (dir, cache) = temp_cache(100, 2);
        let k1 = make_key("itunes", "search", &["a"]);
        let k2 = make_key("itunes", "search", &["b"]);
        let k3 = make_key("itunes", "search", &["c"]);

        cache.set_at(&k1, "1", 1000);
        cache.set_at(&k2, "2", 1010);
        // Touch k1 at t=1080 so k2 becomes least-recently-used
        assert_eq!(cache.get_at(&k1, 1080).as_deref(), Some("1"));
        // Insert k3 -> max_entries=2 evicts k2, keeps k1 & k3
        cache.set_at(&k3, "3", 1090);
        assert!(cache.get_at(&k2, 1095).is_none());
        assert_eq!(cache.get_at(&k1, 1095).as_deref(), Some("1"));
        assert_eq!(cache.get_at(&k3, 1095).as_deref(), Some("3"));

        // Past TTL (createdAt=1000, ttl=100 -> expired at 1101)
        assert!(cache.get_at(&k1, 1101).is_none());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn cache_atomic_concurrent_writes_leave_no_corrupt_or_tmp_files() {
        let (dir, _) = temp_cache(3600, 100);
        let dir_shared = std::sync::Arc::new(dir.clone());
        let key = make_key("discogs", "release", &["12345"]);

        let mut handles = Vec::new();
        for i in 0..8 {
            let d = dir_shared.clone();
            let k = key.clone();
            handles.push(std::thread::spawn(move || {
                let c = LookupCache::new((*d).clone(), 3600, 100, DEFAULT_MAX_BYTES);
                for j in 0..10 {
                    let payload = format!(r#"{{"worker":{},"iter":{}}}"#, i, j);
                    c.set(&k, &payload);
                    if let Some(val) = c.get(&k) {
                        assert!(serde_json::from_str::<serde_json::Value>(&val).is_ok());
                    }
                }
            }));
        }
        for h in handles {
            h.join().unwrap();
        }

        let check = LookupCache::new(dir.clone(), 3600, 100, DEFAULT_MAX_BYTES);
        let final_val = check.get(&key).expect("entry should exist");
        assert!(serde_json::from_str::<serde_json::Value>(&final_val).is_ok());
        // No stray .tmp files left behind
        let tmp_count = fs::read_dir(&dir)
            .unwrap()
            .flatten()
            .filter(|e| e.path().extension().and_then(|s| s.to_str()) == Some("tmp"))
            .count();
        assert_eq!(tmp_count, 0);
        let _ = fs::remove_dir_all(&dir);
    }
}
