//! Moving and renaming audio files without losing or duplicating them.

use std::ffi::OsString;
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::Path;

use uuid::Uuid;

/// Files that systems create on their own; a folder with nothing else counts as empty
const SYSTEM_FILES: &[&str] = &[".DS_Store", "Thumbs.db", "desktop.ini"];

/// Both paths lead to one file and differ only in letter case, so `dest` "exists" on NTFS and APFS
/// although nothing is in the way.
pub fn is_case_rename(src: &Path, dest: &Path) -> bool {
    let lower = |p: &Path| p.to_string_lossy().replace('\\', "/").to_lowercase();
    src != dest && lower(src) == lower(dest) && same_file::is_same_file(src, dest).unwrap_or(false)
}

fn is_cross_device(error: &io::Error) -> bool {
    // ERROR_NOT_SAME_DEVICE on Windows, EXDEV elsewhere
    error.raw_os_error() == Some(if cfg!(windows) { 17 } else { 18 })
}

/// Renames a file. The player closes its file a moment after it is told to, and antivirus programs
/// open new files, so Windows gets half a second before "file is in use" counts as an error.
pub fn rename(src: &Path, dest: &Path) -> io::Result<()> {
    let mut result = fs::rename(src, dest);
    for _ in 0..10 {
        // ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION
        let in_use = cfg!(windows)
            && matches!(&result, Err(e) if matches!(e.raw_os_error(), Some(5 | 32 | 33)));
        if !in_use {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
        result = fs::rename(src, dest);
    }
    result
}

/// Moves a file. After an error the source is still there and no copy is left at `dest`.
pub fn move_file(src: &Path, dest: &Path) -> io::Result<()> {
    match rename(src, dest) {
        Err(e) if is_cross_device(&e) => copy_then_remove(src, dest),
        other => other,
    }
}

fn copy_then_remove(src: &Path, dest: &Path) -> io::Result<()> {
    copy_file(src, dest)?;
    fs::remove_file(src).inspect_err(|_| {
        let _ = fs::remove_file(dest);
    })
}

/// Copies through a temporary name, so an interrupted copy never looks like a finished file
pub fn copy_file(src: &Path, dest: &Path) -> io::Result<()> {
    let folder = dest.parent().ok_or(io::ErrorKind::InvalidInput)?;
    let temp = folder.join(format!(".tagcraft-{}.tmp", Uuid::new_v4()));
    let result = (|| {
        let copied = fs::copy(src, &temp)?;
        if copied != fs::metadata(src)?.len() || copied != fs::metadata(&temp)?.len() {
            return Err(io::Error::other("The copy is incomplete"));
        }
        // Read-only files cannot be opened for writing on Windows; the copy itself is complete
        if let Ok(file) = File::options().write(true).open(&temp) {
            file.sync_all()?;
        }
        if dest.exists() {
            return Err(io::ErrorKind::AlreadyExists.into());
        }
        fs::rename(&temp, dest)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&temp);
    }
    result
}

/// Writes a complete file or nothing. An existing file is only replaced with `overwrite`, even when
/// it appears while this runs; returns whether the file was written.
pub fn write_file(dest: &Path, content: &[u8], overwrite: bool) -> io::Result<bool> {
    if !overwrite && dest.symlink_metadata().is_ok() {
        return Ok(false);
    }
    let folder = dest.parent().ok_or(io::ErrorKind::InvalidInput)?;
    let temp = folder.join(format!(".tagcraft-{}.tmp", Uuid::new_v4()));
    let result = (|| {
        let mut file = File::options().write(true).create_new(true).open(&temp)?;
        file.write_all(content)?;
        file.sync_all()?;
        drop(file);
        if overwrite {
            return rename(&temp, dest).map(|()| true);
        }
        // Unlike a rename, a hard link never replaces a file. FAT volumes have none.
        match fs::hard_link(&temp, dest) {
            Ok(()) => fs::remove_file(&temp).map(|()| true),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => Ok(false),
            Err(_) if dest.symlink_metadata().is_ok() => Ok(false),
            Err(_) => rename(&temp, dest).map(|()| true),
        }
    })();
    if !matches!(result, Ok(true)) {
        let _ = fs::remove_file(&temp);
    }
    result
}

/// Removes a folder that is empty or holds only `SYSTEM_FILES`
pub fn remove_empty_folder(folder: &Path) -> bool {
    let Ok(entries) = fs::read_dir(folder) else {
        return false;
    };
    let mut names: Vec<OsString> = Vec::new();
    for entry in entries {
        match entry {
            Ok(e) if SYSTEM_FILES.iter().any(|s| e.file_name().eq_ignore_ascii_case(s)) => {
                names.push(e.file_name());
            }
            _ => return false,
        }
    }
    for name in names {
        if fs::remove_file(folder.join(name)).is_err() {
            return false;
        }
    }
    fs::remove_dir(folder).is_ok()
}

/// Temporary files left behind by a crash or power loss. Fresh ones may belong to a running save.
pub fn remove_stale_temp_file(path: &Path) {
    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    // ".tagcraft-<uuid>.tmp"; macOS versions up to 1.4.1 used ".<file>.tagcraft-<8 digits>.tmp"
    let is_ours = name.starts_with('.')
        && name.strip_suffix(".tmp").and_then(|n| n.rsplit_once(".tagcraft-")).is_some_and(|(_, id)| {
            matches!(id.len(), 8 | 36) && id.chars().all(|c| c.is_ascii_hexdigit() || c == '-')
        });
    let is_old = fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.elapsed().ok())
        .is_some_and(|age| age.as_secs() > 24 * 3600);
    if is_ours && is_old {
        let _ = fs::remove_file(path);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    struct Folder(PathBuf);
    impl Folder {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!("tagcraft-ops-{}", Uuid::new_v4()));
            fs::create_dir(&path).unwrap();
            Self(path)
        }
        fn file(&self, name: &str) -> PathBuf {
            let path = self.0.join(name);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(&path, name).unwrap();
            path
        }
    }
    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[cfg(unix)]
    #[test]
    fn failed_move_leaves_no_copy() {
        use std::os::unix::fs::PermissionsExt;
        let folder = Folder::new();
        let src = folder.file("locked/a.flac");
        let dest = folder.0.join("a.flac");
        let locked = src.parent().unwrap();
        fs::set_permissions(locked, fs::Permissions::from_mode(0o555)).unwrap();
        let results = [move_file(&src, &dest), copy_then_remove(&src, &dest)];
        fs::set_permissions(locked, fs::Permissions::from_mode(0o755)).unwrap();
        assert!(results.iter().all(Result::is_err));
        assert!(src.exists() && !dest.exists());
        assert_eq!(fs::read_dir(&folder.0).unwrap().count(), 1);
    }

    #[test]
    fn copy_then_remove_moves_the_content() {
        let folder = Folder::new();
        let (src, dest) = (folder.file("a.flac"), folder.0.join("b.flac"));
        copy_then_remove(&src, &dest).unwrap();
        assert!(!src.exists());
        assert_eq!(fs::read(dest).unwrap(), b"a.flac");
    }

    #[test]
    fn only_folders_without_user_files_are_removed() {
        let folder = Folder::new();
        folder.file("junk/.DS_Store");
        folder.file("junk/Thumbs.db");
        let notes = folder.file("notes/readme.txt");
        folder.file("notes/.DS_Store");
        assert!(remove_empty_folder(&folder.0.join("junk")));
        assert!(!remove_empty_folder(&folder.0.join("notes")));
        assert!(notes.exists() && notes.with_file_name(".DS_Store").exists());
    }

    #[test]
    fn stale_temp_files_are_recognised_by_name_and_age() {
        let folder = Folder::new();
        let old = std::time::SystemTime::now() - std::time::Duration::from_secs(48 * 3600);
        let id = Uuid::new_v4();
        let cases = [
            (format!(".tagcraft-{id}.tmp"), true, false),
            (".Song.mp3.tagcraft-1A2B3C4D.tmp".to_string(), true, false),
            (format!(".tagcraft-{}.tmp", Uuid::new_v4()), false, true), // may be in use
            (".tagcraft-notes.tmp".to_string(), true, true),
            ("song.tmp".to_string(), true, true),
        ];
        for (name, is_old, kept) in cases {
            let path = folder.file(&name);
            if is_old {
                File::options().write(true).open(&path).unwrap().set_modified(old).unwrap();
            }
            remove_stale_temp_file(&path);
            assert_eq!(path.exists(), kept, "{name}");
        }
    }
}
