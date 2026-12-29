use std::fs;
use std::path::{Path, PathBuf};

use tauri::AppHandle;

use crate::models::StoredCredentials;

fn credentials_path_in_dir(dir: &Path) -> Result<PathBuf, String> {
    fs::create_dir_all(dir).map_err(|e| format!("Failed to create config directory: {}", e))?;
    Ok(dir.join("credentials.json"))
}

fn credentials_path(app: &AppHandle) -> Result<PathBuf, String> {
    let dir = crate::paths::shared().resolve_config_dir(app)?;
    credentials_path_in_dir(&dir)
}

pub fn load_credentials_from_dir(dir: &Path) -> StoredCredentials {
    let path = dir.join("credentials.json");
    let Ok(raw) = fs::read_to_string(&path) else {
        return StoredCredentials::default();
    };
    serde_json::from_str(&raw).unwrap_or_default()
}

pub fn save_credentials_in_dir(dir: &Path, creds: &StoredCredentials) -> Result<(), String> {
    let path = credentials_path_in_dir(dir)?;
    let cleaned = StoredCredentials {
        discogs_token: creds.discogs_token.trim().to_string(),
        acoustid_api_key: creds.acoustid_api_key.trim().to_string(),
    };
    let json = serde_json::to_string_pretty(&cleaned).map_err(|e| e.to_string())?;
    fs::write(&path, json).map_err(|e| format!("Failed to save credentials: {}", e))?;

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
    }

    Ok(())
}

pub fn load_credentials(app: &AppHandle) -> StoredCredentials {
    let Ok(path) = credentials_path(app) else {
        return StoredCredentials::default();
    };
    let Ok(raw) = fs::read_to_string(&path) else {
        return StoredCredentials::default();
    };
    serde_json::from_str(&raw).unwrap_or_default()
}

pub fn save_credentials(app: &AppHandle, creds: &StoredCredentials) -> Result<(), String> {
    let dir = crate::paths::shared().resolve_config_dir(app)?;
    save_credentials_in_dir(&dir, creds)
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    #[test]
    fn portable_credentials_save_and_load_strictly_inside_portable_config_dir() {
        let exe_dir = std::env::temp_dir().join(format!("tagcraft-creds-test-{}", Uuid::new_v4()));
        fs::create_dir_all(&exe_dir).unwrap();
        fs::write(exe_dir.join("portable.txt"), "").unwrap();

        let paths = crate::paths::AppPaths::resolve_from(Some(&exe_dir), None);
        assert!(paths.is_portable());

        let creds = StoredCredentials {
            discogs_token: "  tok_123  ".into(),
            acoustid_api_key: "  key_456 ".into(),
        };
        save_credentials_in_dir(paths.config_dir(), &creds).unwrap();

        let expected_file = exe_dir.join("data").join("config").join("credentials.json");
        assert!(expected_file.is_file());

        let loaded = load_credentials_from_dir(paths.config_dir());
        assert_eq!(loaded.discogs_token, "tok_123");
        assert_eq!(loaded.acoustid_api_key, "key_456");

        let _ = fs::remove_dir_all(&exe_dir);
    }
}
