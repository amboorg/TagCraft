use std::fs;
use std::path::{Path, PathBuf};

use once_cell::sync::Lazy;
use tauri::{AppHandle, Manager};

pub const APP_IDENTIFIER: &str = "com.amboorg.tagcraft";
pub const PORTABLE_MARKERS: [&str; 2] = ["portable.txt", ".portable"];
pub const PORTABLE_ENV_VAR: &str = "TAGCRAFT_PORTABLE";

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StorageMode {
    Portable { root: PathBuf },
    Installed,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppPaths {
    mode: StorageMode,
    cache_dir: PathBuf,
    config_dir: PathBuf,
    webview_dir: Option<PathBuf>,
}

static SHARED_PATHS: Lazy<AppPaths> = Lazy::new(AppPaths::detect);

pub fn shared() -> &'static AppPaths {
    &SHARED_PATHS
}

fn is_truthy_env(val: &str) -> bool {
    matches!(
        val.trim().to_ascii_lowercase().as_str(),
        "1" | "true" | "yes" | "on"
    )
}

pub fn has_portable_marker(exe_dir: &Path) -> bool {
    PORTABLE_MARKERS
        .iter()
        .any(|marker| exe_dir.join(marker).exists())
}

pub fn installed_cache_dir() -> PathBuf {
    #[cfg(target_os = "windows")]
    {
        if let Some(local) = std::env::var_os("LOCALAPPDATA") {
            return PathBuf::from(local)
                .join(APP_IDENTIFIER)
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
            .join(APP_IDENTIFIER)
            .join("LookupCache");
    }
    if let Some(home) = std::env::var_os("HOME") {
        return PathBuf::from(home)
            .join(".cache")
            .join(APP_IDENTIFIER)
            .join("LookupCache");
    }
    std::env::temp_dir()
        .join(APP_IDENTIFIER)
        .join("LookupCache")
}

pub fn installed_config_dir() -> PathBuf {
    #[cfg(target_os = "windows")]
    {
        if let Some(appdata) = std::env::var_os("APPDATA") {
            return PathBuf::from(appdata).join(APP_IDENTIFIER);
        }
    }
    #[cfg(target_os = "macos")]
    {
        if let Some(home) = std::env::var_os("HOME") {
            return PathBuf::from(home)
                .join("Library")
                .join("Application Support")
                .join(APP_IDENTIFIER);
        }
    }
    if let Some(xdg) = std::env::var_os("XDG_CONFIG_HOME") {
        return PathBuf::from(xdg).join(APP_IDENTIFIER);
    }
    if let Some(home) = std::env::var_os("HOME") {
        return PathBuf::from(home).join(".config").join(APP_IDENTIFIER);
    }
    std::env::temp_dir().join(APP_IDENTIFIER).join("config")
}

impl AppPaths {
    pub fn detect() -> Self {
        let exe_dir = std::env::current_exe()
            .ok()
            .and_then(|p| p.parent().map(Path::to_path_buf));
        let env_flag = std::env::var(PORTABLE_ENV_VAR).ok();
        Self::resolve_from(exe_dir.as_deref(), env_flag.as_deref())
    }

    pub fn resolve_from(exe_dir: Option<&Path>, portable_env: Option<&str>) -> Self {
        let env_enabled = portable_env.map(is_truthy_env).unwrap_or(false);
        if let Some(dir) = exe_dir {
            if env_enabled || has_portable_marker(dir) {
                let root = dir.join("data");
                return Self {
                    cache_dir: root.join("cache"),
                    config_dir: root.join("config"),
                    webview_dir: Some(root.join("webview2")),
                    mode: StorageMode::Portable { root },
                };
            }
        }

        Self {
            mode: StorageMode::Installed,
            cache_dir: installed_cache_dir(),
            config_dir: installed_config_dir(),
            webview_dir: None,
        }
    }

    pub fn is_portable(&self) -> bool {
        matches!(self.mode, StorageMode::Portable { .. })
    }

    pub fn portable_root(&self) -> Option<&Path> {
        match &self.mode {
            StorageMode::Portable { root } => Some(root.as_path()),
            StorageMode::Installed => None,
        }
    }

    pub fn cache_dir(&self) -> &Path {
        &self.cache_dir
    }

    pub fn config_dir(&self) -> &Path {
        &self.config_dir
    }

    pub fn webview_dir(&self) -> Option<&Path> {
        self.webview_dir.as_deref()
    }

    /// Resolves the config directory for runtime use:
    /// - Portable mode: `<exe_dir>/data/config`
    /// - Installed mode: Tauri's standard `app_config_dir()` (e.g. `%APPDATA%/com.amboorg.tagcraft`)
    pub fn resolve_config_dir(&self, app: &AppHandle) -> Result<PathBuf, String> {
        if self.is_portable() {
            return Ok(self.config_dir.clone());
        }
        app.path()
            .app_config_dir()
            .map_err(|e| format!("Failed to locate config directory: {}", e))
    }

    /// Creates `<exe_dir>/data/{webview2,cache,config}` when running in portable mode.
    /// No-op in installed mode.
    pub fn ensure_portable_dirs(&self) -> std::io::Result<()> {
        let Some(root) = self.portable_root() else {
            return Ok(());
        };
        fs::create_dir_all(root)?;
        fs::create_dir_all(&self.cache_dir)?;
        fs::create_dir_all(&self.config_dir)?;
        if let Some(webview) = &self.webview_dir {
            fs::create_dir_all(webview)?;
        }
        // The folders may already exist on a read-only location, so try a real write
        let probe = root.join(".write-test");
        fs::write(&probe, b"")?;
        fs::remove_file(&probe)
    }
}

/// Must be called at the very start of `main()` / `run()`, before Tauri initializes WebView2.
/// Fails when the portable data folder is not writable: WebView2 could not start there.
pub fn init_process_env() -> Result<&'static AppPaths, String> {
    let paths = shared();
    if let (Some(root), Some(webview_dir)) = (paths.portable_root(), paths.webview_dir()) {
        paths.ensure_portable_dirs().map_err(|e| {
            format!(
                "TagCraft cannot save its data in this folder:\n{}\n\n\
                 Move the TagCraft folder to a place where you can write files, \
                 for example Documents or the Desktop, and start it again.\n\n{}",
                root.display(),
                e
            )
        })?;
        std::env::set_var("WEBVIEW2_USER_DATA_FOLDER", webview_dir);
    }
    Ok(paths)
}

/// Shows an error before any window exists. Release builds have no console on Windows.
pub fn show_startup_error(message: &str) {
    eprintln!("{message}");
    #[cfg(target_os = "windows")]
    {
        #[link(name = "user32")]
        extern "system" {
            fn MessageBoxW(
                hwnd: *mut std::ffi::c_void,
                text: *const u16,
                caption: *const u16,
                kind: u32,
            ) -> i32;
        }
        const MB_ICONERROR: u32 = 0x10;
        let wide = |s: &str| s.encode_utf16().chain([0]).collect::<Vec<u16>>();
        let (text, caption) = (wide(message), wide("TagCraft Portable"));
        // SAFETY: both strings are NUL-terminated and outlive the call; a null owner is allowed.
        unsafe {
            MessageBoxW(
                std::ptr::null_mut(),
                text.as_ptr(),
                caption.as_ptr(),
                MB_ICONERROR,
            );
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    fn temp_exe_dir() -> PathBuf {
        let dir = std::env::temp_dir().join(format!("tagcraft-portable-test-{}", Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn portable_txt_marker_redirects_all_paths_under_exe_data_dir() {
        let exe_dir = temp_exe_dir();
        fs::write(exe_dir.join("portable.txt"), "portable mode\n").unwrap();

        let paths = AppPaths::resolve_from(Some(&exe_dir), None);
        assert!(paths.is_portable());
        assert_eq!(paths.portable_root(), Some(exe_dir.join("data").as_path()));
        assert_eq!(paths.cache_dir(), exe_dir.join("data").join("cache"));
        assert_eq!(paths.config_dir(), exe_dir.join("data").join("config"));
        assert_eq!(
            paths.webview_dir(),
            Some(exe_dir.join("data").join("webview2").as_path())
        );

        paths.ensure_portable_dirs().unwrap();
        assert!(exe_dir.join("data").is_dir());
        assert!(exe_dir.join("data").join("cache").is_dir());
        assert!(exe_dir.join("data").join("config").is_dir());
        assert!(exe_dir.join("data").join("webview2").is_dir());

        let _ = fs::remove_dir_all(&exe_dir);
    }

    #[test]
    fn dot_portable_marker_and_env_var_enable_portable_mode() {
        let exe_dir = temp_exe_dir();
        fs::write(exe_dir.join(".portable"), "").unwrap();

        let from_dot = AppPaths::resolve_from(Some(&exe_dir), None);
        assert!(from_dot.is_portable());
        assert_eq!(from_dot.cache_dir(), exe_dir.join("data").join("cache"));
        assert_eq!(from_dot.config_dir(), exe_dir.join("data").join("config"));
        assert_eq!(
            from_dot.webview_dir(),
            Some(exe_dir.join("data").join("webview2").as_path())
        );

        fs::remove_file(exe_dir.join(".portable")).unwrap();
        let from_env = AppPaths::resolve_from(Some(&exe_dir), Some("1"));
        assert!(from_env.is_portable());
        assert_eq!(from_env.cache_dir(), exe_dir.join("data").join("cache"));

        let from_env_false = AppPaths::resolve_from(Some(&exe_dir), Some("0"));
        assert!(!from_env_false.is_portable());

        let _ = fs::remove_dir_all(&exe_dir);
    }

    #[test]
    fn installed_mode_uses_standard_system_paths_without_marker() {
        let exe_dir = temp_exe_dir();

        let paths = AppPaths::resolve_from(Some(&exe_dir), None);
        assert!(!paths.is_portable());
        assert_eq!(paths.portable_root(), None);
        assert_eq!(paths.webview_dir(), None);
        assert_eq!(paths.cache_dir(), installed_cache_dir());
        assert_eq!(paths.config_dir(), installed_config_dir());
        assert!(!paths.cache_dir().starts_with(&exe_dir));
        assert!(!paths.config_dir().starts_with(&exe_dir));

        paths.ensure_portable_dirs().unwrap();
        assert!(!exe_dir.join("data").exists());

        let _ = fs::remove_dir_all(&exe_dir);
    }

    #[test]
    fn portable_cache_writes_strictly_inside_portable_data_cache() {
        let exe_dir = temp_exe_dir();
        fs::write(exe_dir.join("portable.txt"), "").unwrap();

        let paths = AppPaths::resolve_from(Some(&exe_dir), None);
        let cache = crate::cache::LookupCache::new(
            paths.cache_dir().to_path_buf(),
            crate::cache::DEFAULT_TTL_SECS,
            crate::cache::DEFAULT_MAX_ENTRIES,
            crate::cache::DEFAULT_MAX_BYTES,
        );
        let key = crate::cache::make_key("musicbrainz", "release", &["artist", "album"]);
        cache.set_at(&key, r#"{"ok":true}"#, 1000);

        let stored_file = cache.file_path_for_key(&key);
        assert!(stored_file.starts_with(exe_dir.join("data").join("cache")));
        assert!(stored_file.is_file());
        assert_eq!(cache.get_at(&key, 1005).as_deref(), Some(r#"{"ok":true}"#));

        let _ = fs::remove_dir_all(&exe_dir);
    }

    #[test]
    fn unusable_portable_data_folder_is_reported() {
        let exe_dir = temp_exe_dir();
        fs::write(exe_dir.join("portable.txt"), "").unwrap();
        fs::write(exe_dir.join("data"), "not a folder").unwrap();

        let paths = AppPaths::resolve_from(Some(&exe_dir), None);
        assert!(paths.ensure_portable_dirs().is_err());

        let _ = fs::remove_dir_all(&exe_dir);
    }
}
