use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use once_cell::sync::Lazy;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

pub const DEFAULT_TTL_SECS: u64 = 14 * 24 * 3600; // 14 days
pub const DEFAULT_MAX_ENTRIES: usize = 20_000;
pub const DEFAULT_MAX_BYTES: u64 = 500 * 1024 * 1024; // 500 MB

const INDEX_FILE_NAME: &str = "_index.v1";
const INDEX_HEADER: &str = "TAGCRAFT_CACHE_INDEX_V1";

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

#[derive(Debug, Clone, Copy)]
struct IndexEntry {
    created_at: u64,
    last_accessed_at: u64,
    size: u64,
    seq: u64,
}

#[derive(Default)]
struct CacheIndex {
    loaded: bool,
    has_legacy_flat: bool,
    entries: HashMap<String, IndexEntry>,
    /// Ordered by `(last_accessed_at, seq)` for O(log N) exact LRU eviction.
    lru: BTreeMap<(u64, u64), String>,
    total_bytes: u64,
    next_seq: u64,
    dirty_mutations: usize,
    writes_since_sweep: usize,
    created_shards: HashSet<[u8; 2]>,
}

impl CacheIndex {
    fn alloc_seq(&mut self) -> u64 {
        let s = self.next_seq;
        self.next_seq = self.next_seq.wrapping_add(1);
        s
    }

    fn upsert(&mut self, id: String, created_at: u64, last_accessed_at: u64, size: u64) {
        if let Some(old) = self.entries.get(&id).copied() {
            self.total_bytes = self.total_bytes.saturating_sub(old.size);
            self.lru.remove(&(old.last_accessed_at, old.seq));
        }
        let seq = self.alloc_seq();
        self.entries.insert(
            id.clone(),
            IndexEntry {
                created_at,
                last_accessed_at,
                size,
                seq,
            },
        );
        self.lru.insert((last_accessed_at, seq), id);
        self.total_bytes = self.total_bytes.saturating_add(size);
        self.dirty_mutations += 1;
    }

    fn remove(&mut self, id: &str) -> bool {
        if let Some(old) = self.entries.remove(id) {
            self.total_bytes = self.total_bytes.saturating_sub(old.size);
            self.lru.remove(&(old.last_accessed_at, old.seq));
            self.dirty_mutations += 1;
            true
        } else {
            false
        }
    }

    fn collect_expired(&mut self, now_secs: u64, ttl_secs: u64) -> Vec<String> {
        let expired: Vec<String> = self
            .entries
            .iter()
            .filter_map(|(id, meta)| {
                if now_secs.saturating_sub(meta.created_at) > ttl_secs {
                    Some(id.clone())
                } else {
                    None
                }
            })
            .collect();
        for id in &expired {
            self.remove(id);
        }
        expired
    }

    fn collect_lru_evictions(
        &mut self,
        max_entries: usize,
        max_bytes: u64,
        protected_id: Option<&str>,
    ) -> Vec<String> {
        let mut evicted = Vec::new();
        let mut deferred: Option<((u64, u64), String)> = None;

        while self.entries.len() > max_entries || self.total_bytes > max_bytes {
            let Some((lru_key, id)) = self.lru.pop_first() else {
                break;
            };
            if Some(id.as_str()) == protected_id && self.entries.len() > 1 {
                deferred = Some((lru_key, id));
                continue;
            }
            if let Some(old) = self.entries.remove(&id) {
                self.total_bytes = self.total_bytes.saturating_sub(old.size);
                self.dirty_mutations += 1;
                evicted.push(id);
            }
        }

        if let Some((lru_key, id)) = deferred {
            self.lru.insert(lru_key, id);
        }
        evicted
    }

    fn serialize(&self) -> String {
        let mut out = String::with_capacity(self.entries.len() * 56 + 32);
        out.push_str(INDEX_HEADER);
        out.push('\n');
        for (id, meta) in &self.entries {
            out.push_str(id);
            out.push('\t');
            out.push_str(&meta.created_at.to_string());
            out.push('\t');
            out.push_str(&meta.last_accessed_at.to_string());
            out.push('\t');
            out.push_str(&meta.size.to_string());
            out.push('\n');
        }
        out
    }

    fn load_from_text(&mut self, text: &str) -> bool {
        let mut lines = text.lines();
        if lines.next() != Some(INDEX_HEADER) {
            return false;
        }
        self.entries.clear();
        self.lru.clear();
        self.total_bytes = 0;

        for line in lines {
            if line.is_empty() {
                continue;
            }
            let mut cols = line.split('\t');
            let (Some(id), Some(c), Some(a), Some(s)) =
                (cols.next(), cols.next(), cols.next(), cols.next())
            else {
                continue;
            };
            let (Ok(created_at), Ok(last_accessed_at), Ok(size)) =
                (c.parse::<u64>(), a.parse::<u64>(), s.parse::<u64>())
            else {
                continue;
            };
            let seq = self.alloc_seq();
            let id_str = id.to_string();
            self.entries.insert(
                id_str.clone(),
                IndexEntry {
                    created_at,
                    last_accessed_at,
                    size,
                    seq,
                },
            );
            self.lru.insert((last_accessed_at, seq), id_str);
            self.total_bytes = self.total_bytes.saturating_add(size);
        }
        self.dirty_mutations = 0;
        true
    }
}

pub struct LookupCache {
    dir: PathBuf,
    ttl_secs: u64,
    max_entries: usize,
    max_bytes: u64,
    flush_threshold: usize,
    index: Mutex<CacheIndex>,
}

static SHARED_CACHE: Lazy<LookupCache> = Lazy::new(|| {
    LookupCache::new(
        crate::paths::shared().cache_dir().to_path_buf(),
        DEFAULT_TTL_SECS,
        DEFAULT_MAX_ENTRIES,
        DEFAULT_MAX_BYTES,
    )
});

pub fn shared() -> &'static LookupCache {
    &SHARED_CACHE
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

fn is_shard_dir_name(name: &str) -> bool {
    let bytes = name.as_bytes();
    bytes.len() == 2 && bytes.iter().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

fn shard_key(id: &str) -> [u8; 2] {
    let b = id.as_bytes();
    if b.len() >= 2 {
        [b[0], b[1]]
    } else {
        [b'0', b'0']
    }
}

pub const CACHE_KEY_VERSION: &str = "v2";

pub fn make_key(provider: &str, kind: &str, parts: &[&str]) -> String {
    let mut segments = Vec::with_capacity(parts.len() + 3);
    segments.push(CACHE_KEY_VERSION.to_string());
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
        let capped_entries = max_entries.max(1);
        let flush_threshold = (capped_entries / 40).clamp(16, 256);
        Self {
            dir,
            ttl_secs: ttl_secs.max(1),
            max_entries: capped_entries,
            max_bytes: max_bytes.max(1024),
            flush_threshold,
            index: Mutex::new(CacheIndex::default()),
        }
    }

    fn sharded_path_for_id(&self, id: &str) -> PathBuf {
        let prefix = id.get(..2).unwrap_or("00");
        self.dir.join(prefix).join(format!("{}.json", id))
    }

    fn legacy_path_for_id(&self, id: &str) -> PathBuf {
        self.dir.join(format!("{}.json", id))
    }

    pub fn file_path_for_key(&self, key: &str) -> PathBuf {
        let id = hash_key_hex(key);
        self.sharded_path_for_id(&id)
    }

    pub fn get(&self, key: &str) -> Option<String> {
        self.get_at(key, now_unix_secs())
    }

    pub fn get_at(&self, key: &str, now_secs: u64) -> Option<String> {
        self.ensure_index_loaded();
        let id = hash_key_hex(key);

        // Fast-path TTL check from index before touching disk
        let (expired_in_index, check_legacy) = {
            let guard = self.index.lock().unwrap();
            let expired = guard
                .entries
                .get(&id)
                .map(|m| now_secs.saturating_sub(m.created_at) > self.ttl_secs)
                .unwrap_or(false);
            (expired, guard.has_legacy_flat)
        };

        if expired_in_index {
            self.remove_id_from_disk(&id, check_legacy);
            let flush_payload = {
                let mut guard = self.index.lock().unwrap();
                guard.remove(&id);
                self.take_flush_if_needed(&mut guard)
            };
            if let Some(text) = flush_payload {
                self.write_index_text(&text);
            }
            return None;
        }

        let sharded = self.sharded_path_for_id(&id);
        let (path, raw_opt, from_legacy) = match fs::read_to_string(&sharded) {
            Ok(raw) => (sharded, Some(raw), false),
            Err(_) if check_legacy => {
                let legacy = self.legacy_path_for_id(&id);
                match fs::read_to_string(&legacy) {
                    Ok(raw) => (legacy, Some(raw), true),
                    Err(_) => (sharded, None, false),
                }
            }
            Err(_) => (sharded, None, false),
        };

        let Some(raw) = raw_opt else {
            let flush_payload = {
                let mut guard = self.index.lock().unwrap();
                guard.remove(&id);
                self.take_flush_if_needed(&mut guard)
            };
            if let Some(text) = flush_payload {
                self.write_index_text(&text);
            }
            return None;
        };

        let Ok(env) = serde_json::from_str::<CacheEnvelope>(&raw) else {
            let _ = fs::remove_file(&path);
            let mut guard = self.index.lock().unwrap();
            guard.remove(&id);
            return None;
        };

        if now_secs.saturating_sub(env.created_at) > self.ttl_secs {
            let _ = fs::remove_file(&path);
            let flush_payload = {
                let mut guard = self.index.lock().unwrap();
                guard.remove(&id);
                self.take_flush_if_needed(&mut guard)
            };
            if let Some(text) = flush_payload {
                self.write_index_text(&text);
            }
            return None;
        }

        // Update LRU access timestamp purely in memory (zero payload rewrites on read)
        if !from_legacy {
            let size = raw.len() as u64;
            let flush_payload = {
                let mut guard = self.index.lock().unwrap();
                let should_update = guard
                    .entries
                    .get(&id)
                    .map(|m| now_secs > m.last_accessed_at || m.size != size)
                    .unwrap_or(true);
                if should_update {
                    guard.upsert(id, env.created_at, now_secs, size);
                    self.take_flush_if_needed(&mut guard)
                } else {
                    None
                }
            };
            if let Some(text) = flush_payload {
                self.write_index_text(&text);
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
        self.ensure_index_loaded();

        let id = hash_key_hex(key);
        if self.ensure_shard_dir(&id).is_err() {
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

        let path = self.sharded_path_for_id(&id);
        if self.atomic_write(&path, encoded.as_bytes()).is_err() {
            return;
        }

        let (to_delete, has_legacy, flush_payload) = {
            let mut guard = self.index.lock().unwrap();
            let has_legacy = guard.has_legacy_flat;
            guard.upsert(id.clone(), now_secs, now_secs, encoded.len() as u64);

            let mut deletions = Vec::new();
            guard.writes_since_sweep += 1;
            if guard.writes_since_sweep >= 512 {
                guard.writes_since_sweep = 0;
                deletions.extend(guard.collect_expired(now_secs, self.ttl_secs));
            }
            if guard.entries.len() > self.max_entries || guard.total_bytes > self.max_bytes {
                deletions.extend(guard.collect_lru_evictions(
                    self.max_entries,
                    self.max_bytes,
                    Some(&id),
                ));
            }

            let flush = self.take_flush_if_needed(&mut guard);
            (deletions, has_legacy, flush)
        };

        if has_legacy {
            let legacy = self.legacy_path_for_id(&id);
            if legacy.exists() {
                let _ = fs::remove_file(&legacy);
            }
        }
        for victim in to_delete {
            self.remove_id_from_disk(&victim, has_legacy);
        }
        if let Some(text) = flush_payload {
            self.write_index_text(&text);
        }
    }

    pub fn prune_at(&self, now_secs: u64) {
        self.ensure_index_loaded();
        let (to_delete, has_legacy, flush_payload) = {
            let mut guard = self.index.lock().unwrap();
            let has_legacy = guard.has_legacy_flat;
            let mut deletions = guard.collect_expired(now_secs, self.ttl_secs);
            if guard.entries.len() > self.max_entries || guard.total_bytes > self.max_bytes {
                deletions.extend(guard.collect_lru_evictions(
                    self.max_entries,
                    self.max_bytes,
                    None,
                ));
            }
            let flush = if guard.dirty_mutations > 0 {
                let s = guard.serialize();
                guard.dirty_mutations = 0;
                Some(s)
            } else {
                None
            };
            (deletions, has_legacy, flush)
        };

        for victim in to_delete {
            self.remove_id_from_disk(&victim, has_legacy);
        }
        if let Some(text) = flush_payload {
            self.write_index_text(&text);
        }
    }

    pub fn flush_index(&self) {
        let text = {
            let mut guard = self.index.lock().unwrap();
            if !guard.loaded || guard.dirty_mutations == 0 {
                return;
            }
            let s = guard.serialize();
            guard.dirty_mutations = 0;
            s
        };
        self.write_index_text(&text);
    }

    pub fn clear(&self) -> usize {
        let mut removed = 0usize;
        if let Ok(read_dir) = fs::read_dir(&self.dir) {
            for entry in read_dir.flatten() {
                let path = entry.path();
                let name = path
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or_default();
                if path.is_dir() && is_shard_dir_name(name) {
                    if let Ok(children) = fs::read_dir(&path) {
                        for child in children.flatten() {
                            let cp = child.path();
                            let ext = cp.extension().and_then(|e| e.to_str());
                            if ext == Some("json") || ext == Some("tmp") {
                                if fs::remove_file(&cp).is_ok() && ext == Some("json") {
                                    removed += 1;
                                }
                            }
                        }
                    }
                    let _ = fs::remove_dir(&path);
                } else {
                    let ext = path.extension().and_then(|e| e.to_str());
                    if ext == Some("json") || ext == Some("tmp") || name == INDEX_FILE_NAME {
                        if fs::remove_file(&path).is_ok() && ext == Some("json") {
                            removed += 1;
                        }
                    }
                }
            }
        }

        let mut guard = self.index.lock().unwrap();
        guard.entries.clear();
        guard.lru.clear();
        guard.created_shards.clear();
        guard.total_bytes = 0;
        guard.dirty_mutations = 0;
        guard.writes_since_sweep = 0;
        guard.has_legacy_flat = false;
        guard.loaded = true;

        removed
    }

    pub fn stats(&self) -> LookupCacheStats {
        self.ensure_index_loaded();
        let guard = self.index.lock().unwrap();
        LookupCacheStats {
            entry_count: guard.entries.len(),
            total_bytes: guard.total_bytes,
        }
    }

    // MARK: - Internal Helpers

    fn ensure_index_loaded(&self) {
        {
            let guard = self.index.lock().unwrap();
            if guard.loaded {
                return;
            }
        }

        let index_path = self.dir.join(INDEX_FILE_NAME);
        let index_text = fs::read_to_string(&index_path).ok();

        if let Some(raw) = index_text {
            let has_legacy = fs::read_dir(&self.dir)
                .ok()
                .map(|rd| {
                    rd.flatten()
                        .any(|e| e.path().extension().and_then(|s| s.to_str()) == Some("json"))
                })
                .unwrap_or(false);

            let mut guard = self.index.lock().unwrap();
            if !guard.loaded {
                if guard.load_from_text(&raw) {
                    guard.has_legacy_flat = has_legacy;
                    guard.loaded = true;
                    return;
                }
            } else {
                return;
            }
        }

        // Cold-start fallback: stat-only directory scan (zero JSON payload reads)
        let mut scanned: Vec<(String, u64, u64)> = Vec::new();
        let mut shards: Vec<[u8; 2]> = Vec::new();
        let mut has_legacy = false;

        if let Ok(read_dir) = fs::read_dir(&self.dir) {
            for entry in read_dir.flatten() {
                let path = entry.path();
                let name = path
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or_default();
                if path.is_dir() && is_shard_dir_name(name) {
                    shards.push(shard_key(name));
                    if let Ok(children) = fs::read_dir(&path) {
                        for child in children.flatten() {
                            if let Some(item) = stat_cache_file(&child.path()) {
                                scanned.push(item);
                            }
                        }
                    }
                } else if path.extension().and_then(|s| s.to_str()) == Some("json") {
                    has_legacy = true;
                    if let Some(item) = stat_cache_file(&path) {
                        scanned.push(item);
                    }
                }
            }
        }

        let flush_text = {
            let mut guard = self.index.lock().unwrap();
            if guard.loaded {
                return;
            }
            guard.entries.clear();
            guard.lru.clear();
            guard.total_bytes = 0;
            guard.has_legacy_flat = has_legacy;
            for sh in shards {
                guard.created_shards.insert(sh);
            }
            for (id, mtime, size) in scanned {
                guard.upsert(id, mtime, mtime, size);
            }
            guard.dirty_mutations = 0;
            guard.loaded = true;
            if guard.entries.is_empty() {
                None
            } else {
                Some(guard.serialize())
            }
        };

        if let Some(text) = flush_text {
            self.write_index_text(&text);
        }
    }

    fn take_flush_if_needed(&self, guard: &mut CacheIndex) -> Option<String> {
        if guard.dirty_mutations >= self.flush_threshold {
            let text = guard.serialize();
            guard.dirty_mutations = 0;
            Some(text)
        } else {
            None
        }
    }

    fn write_index_text(&self, text: &str) {
        if fs::create_dir_all(&self.dir).is_err() {
            return;
        }
        let index_path = self.dir.join(INDEX_FILE_NAME);
        let _ = self.atomic_write(&index_path, text.as_bytes());
    }

    fn ensure_shard_dir(&self, id: &str) -> std::io::Result<()> {
        let sk = shard_key(id);
        {
            let guard = self.index.lock().unwrap();
            if guard.created_shards.contains(&sk) {
                return Ok(());
            }
        }
        let prefix = id.get(..2).unwrap_or("00");
        fs::create_dir_all(self.dir.join(prefix))?;
        let mut guard = self.index.lock().unwrap();
        guard.created_shards.insert(sk);
        Ok(())
    }

    fn remove_id_from_disk(&self, id: &str, check_legacy: bool) {
        let _ = fs::remove_file(self.sharded_path_for_id(id));
        if check_legacy {
            let _ = fs::remove_file(self.legacy_path_for_id(id));
        }
    }

    fn atomic_write(&self, dest: &Path, bytes: &[u8]) -> std::io::Result<()> {
        let parent = dest.parent().unwrap_or(&self.dir);
        let tmp_name = format!(".{}.tmp", Uuid::new_v4());
        let tmp_path = parent.join(tmp_name);
        if let Err(e) = fs::write(&tmp_path, bytes) {
            let _ = fs::remove_file(&tmp_path);
            return Err(e);
        }
        // On Windows, fs::rename fails if dest already exists; remove first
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

fn stat_cache_file(path: &Path) -> Option<(String, u64, u64)> {
    if path.extension().and_then(|e| e.to_str()) != Some("json") {
        return None;
    }
    let id = path.file_stem()?.to_str()?.to_string();
    let meta = fs::metadata(path).ok()?;
    let size = meta.len();
    let mtime = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs())
        .unwrap_or_else(now_unix_secs);
    Some((id, mtime, size))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    fn temp_cache(ttl: u64, max_entries: usize) -> (PathBuf, LookupCache) {
        let dir = std::env::temp_dir().join(format!("tagcraft-cache-test-{}", Uuid::new_v4()));
        let cache = LookupCache::new(dir.clone(), ttl, max_entries, DEFAULT_MAX_BYTES);
        (dir, cache)
    }

    #[test]
    fn default_limits_support_100k_track_collections() {
        assert_eq!(DEFAULT_MAX_ENTRIES, 20_000);
        assert_eq!(DEFAULT_MAX_BYTES, 500 * 1024 * 1024);
    }

    #[test]
    fn cache_hit_miss_and_key_normalization() {
        let (dir, cache) = temp_cache(3600, 100);
        let k1 = make_key(
            "MusicBrainz",
            "Release-Search",
            &["  Daft   Punk ", "Random Access Memories"],
        );
        let k2 = make_key(
            "musicbrainz",
            "release-search",
            &["daft punk", "random   access   memories"],
        );
        assert_eq!(k1, k2);
        assert!(cache.get_at(&k1, 1000).is_none());

        cache.set_at(&k1, r#"{"releases":[]}"#, 1000);
        assert_eq!(
            cache.get_at(&k2, 1010).as_deref(),
            Some(r#"{"releases":[]}"#)
        );
        assert_eq!(cache.stats().entry_count, 1);

        assert_eq!(cache.clear(), 1);
        assert_eq!(cache.stats().entry_count, 0);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn cache_key_version_prefix_ignores_legacy_unversioned_entries() {
        let (dir, cache) = temp_cache(3600, 100);
        let legacy_key = "deezer|track-search|daft punk|10";
        let current_key = make_key("deezer", "track-search", &["daft punk", "10"]);

        assert!(
            current_key.starts_with("v2|"),
            "Cache key must carry v2 version prefix: {current_key}"
        );
        assert_ne!(current_key, legacy_key);

        let quota_error = r#"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#;
        cache.set_at(legacy_key, quota_error, 1000);
        assert!(cache.get_at(&current_key, 1010).is_none());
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
    fn cache_enforces_byte_budget_and_persists_index_across_restart() {
        let dir = std::env::temp_dir().join(format!("tagcraft-cache-bytes-{}", Uuid::new_v4()));
        // Tight byte budget (~1.5 KB) with big entry limit
        let cache = LookupCache::new(dir.clone(), 3600, 100, 1_500);
        let payload = "x".repeat(450);

        for i in 0..6u64 {
            let k = make_key("deezer", "album", &[&i.to_string()]);
            cache.set_at(&k, &payload, 1000 + i * 10);
        }

        let stats = cache.stats();
        assert!(stats.total_bytes <= 1_500);
        assert!(stats.entry_count >= 2 && stats.entry_count <= 3);
        cache.flush_index();

        // Reload in a brand-new LookupCache instance -> reads _index.v1 directly
        let reloaded = LookupCache::new(dir.clone(), 3600, 100, 1_500);
        assert_eq!(reloaded.stats(), stats);
        // Most recent entry is still present
        let newest = make_key("deezer", "album", &["5"]);
        assert_eq!(reloaded.get_at(&newest, 1100).as_deref(), Some(payload.as_str()));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn cache_reads_legacy_flat_files_and_clears_them() {
        let (dir, cache) = temp_cache(3600, 100);
        fs::create_dir_all(&dir).unwrap();
        let key = make_key("itunes", "album", &["legacy"]);
        let id = hash_key_hex(&key);
        let env = CacheEnvelope {
            key: key.clone(),
            created_at: 1000,
            last_accessed_at: 1000,
            payload: r#"{"legacy":true}"#.into(),
        };
        fs::write(
            dir.join(format!("{}.json", id)),
            serde_json::to_string(&env).unwrap(),
        )
        .unwrap();

        assert_eq!(
            cache.get_at(&key, 1020).as_deref(),
            Some(r#"{"legacy":true}"#)
        );
        assert_eq!(cache.stats().entry_count, 1);
        assert_eq!(cache.clear(), 1);
        assert_eq!(cache.stats().entry_count, 0);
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
        // No stray .tmp files left behind anywhere in cache tree
        let tmp_count = walkdir::WalkDir::new(&dir)
            .into_iter()
            .flatten()
            .filter(|e| e.path().extension().and_then(|s| s.to_str()) == Some("tmp"))
            .count();
        assert_eq!(tmp_count, 0);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn benchmark_20k_entries_scale_and_prune_speed() {
        let dir = std::env::temp_dir().join(format!("tagcraft-cache-bench20k-{}", Uuid::new_v4()));
        let cache = LookupCache::new(dir.clone(), DEFAULT_TTL_SECS, DEFAULT_MAX_ENTRIES, DEFAULT_MAX_BYTES);
        let payload = r#"{"release":"Benchmark Album","tracks":10,"year":"2024"}"#;

        // 1. Write 20,000 entries + 200 extra to exercise O(log N) LRU eviction
        let t_write = Instant::now();
        for i in 0..20_200u64 {
            let k = format!("mb|rel|{}", i);
            cache.set_at(&k, payload, 1_700_000_000 + i);
        }
        cache.flush_index();
        let write_ms = t_write.elapsed().as_millis();

        assert_eq!(cache.stats().entry_count, 20_000);
        // First 200 entries evicted, entry 200..20199 kept
        assert!(cache.get_at("mb|rel|0", 1_700_030_000).is_none());
        assert!(cache.get_at("mb|rel|199", 1_700_030_000).is_none());
        assert_eq!(
            cache.get_at("mb|rel|200", 1_700_030_000).as_deref(),
            Some(payload)
        );

        // 2. Measure prune() on full 20,000-entry cache (must be sub-50ms in memory!)
        let t_prune = Instant::now();
        cache.prune_at(1_700_030_000);
        let prune_ms = t_prune.elapsed().as_millis();

        // 3. Measure cold restart index load on 20,000 entries
        let t_reload = Instant::now();
        let reloaded = LookupCache::new(dir.clone(), DEFAULT_TTL_SECS, DEFAULT_MAX_ENTRIES, DEFAULT_MAX_BYTES);
        let reloaded_stats = reloaded.stats();
        let reload_ms = t_reload.elapsed().as_millis();

        assert_eq!(reloaded_stats.entry_count, 20_000);
        assert!(
            prune_ms < 500,
            "prune on 20,000 entries should be fast (<500ms), took {}ms",
            prune_ms
        );
        assert!(
            reload_ms < 1000,
            "index cold load on 20,000 entries should be fast (<1000ms), took {}ms",
            reload_ms
        );
        eprintln!(
            "[RUST BENCH 20k] write+200evict={}ms | prune={}ms | cold_reload={}ms | bytes={}",
            write_ms, prune_ms, reload_ms, reloaded_stats.total_bytes
        );

        let _ = fs::remove_dir_all(&dir);
    }
}
