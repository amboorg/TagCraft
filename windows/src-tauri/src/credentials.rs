use std::fs;
use std::path::PathBuf;

use tauri::{AppHandle, Manager};

use crate::models::StoredCredentials;

fn credentials_path(app: &AppHandle) -> Result<PathBuf, String> {
    let dir = app
        .path()
        .app_config_dir()
        .map_err(|e| format!("Failed to locate config directory: {}", e))?;
    fs::create_dir_all(&dir).map_err(|e| format!("Failed to create config directory: {}", e))?;
    Ok(dir.join("credentials.json"))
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
    let path = credentials_path(app)?;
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
