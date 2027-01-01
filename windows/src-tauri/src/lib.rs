mod audio;
mod bandcamp;
mod batch_tools;
mod cache;
mod credentials;
mod file_ops;
mod id3_raw;
mod jobs;
mod lookup;
mod lyrics;
mod models;
mod paths;
mod providers;
mod tag_writer;
mod updater;

use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::Arc;

use serde::Serialize;
use tauri::{AppHandle, Emitter, State};
use tokio::sync::Semaphore;

use models::{
    ArtworkPayload, AudioMetadata, AutoTagOptions, CoverArtOption, FpcalcStatus, LoadFailure,
    LoadedTracks, LookupTrackInput, RenameTrackInput, RenameTrackOutcome, SaveTrackInput, SaveTrackOutcome,
    SearchCandidate, StoredCredentials, TrackLookupResult, UpdateCheckResult,
};

/// Events of Auto-Tag carry the ID of their run, so the UI can ignore a stopped one
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct RunEvent<T> {
    run_id: String,
    payload: T,
}

/// Finds the audio files behind files and folders. `load_tracks` then reads them in portions.
#[tauri::command]
async fn scan_audio_paths(paths: Vec<String>) -> Result<Vec<String>, String> {
    tokio::task::spawn_blocking(move || {
        audio::collect_audio_paths(&paths)
            .into_iter()
            .map(|p| p.to_string_lossy().into_owned())
            .collect()
    })
    .await
    .map_err(|e| e.to_string())
}

#[tauri::command]
async fn load_tracks(paths: Vec<String>) -> Result<LoadedTracks, String> {
    let results =
        jobs::run_bounded(paths.clone(), jobs::FILE_JOBS, |p| audio::load_track(Path::new(&p))).await;
    let mut loaded = LoadedTracks::default();
    for (path, result) in paths.into_iter().zip(results) {
        match result.and_then(|r| r) {
            Ok(track) => loaded.tracks.push(track),
            Err(error) => loaded.failed.push(LoadFailure { path, error }),
        }
    }
    Ok(loaded)
}

#[tauri::command]
async fn save_tracks(inputs: Vec<SaveTrackInput>) -> Result<Vec<SaveTrackOutcome>, String> {
    let ids: Vec<String> = inputs.iter().map(|i| i.id.clone()).collect();
    let results = jobs::run_bounded(inputs, jobs::FILE_JOBS, |i| audio::save_track(&i)).await;
    Ok(ids
        .into_iter()
        .zip(results)
        .map(|(id, r)| r.unwrap_or_else(|error| SaveTrackOutcome { id, ok: false, error: Some(error) }))
        .collect())
}

fn inject_credentials(app: &AppHandle, mut options: AutoTagOptions) -> AutoTagOptions {
    let creds = credentials::load_credentials(app);
    if options.discogs_token.trim().is_empty() {
        options.discogs_token = creds.discogs_token;
    }
    if options.acoustid_api_key.trim().is_empty() {
        options.acoustid_api_key = creds.acoustid_api_key;
    }
    options
}

fn dominant_non_empty_tag(values: &[String]) -> String {
    let mut counts: HashMap<String, (String, usize)> = HashMap::new();
    for raw in values {
        let cleaned = lookup::clean_string(raw);
        if cleaned.is_empty() {
            continue;
        }
        let norm = lookup::normalize_for_match(&cleaned);
        if norm.is_empty() {
            continue;
        }
        let entry = counts.entry(norm).or_insert_with(|| (cleaned, 0));
        entry.1 += 1;
    }
    counts
        .into_values()
        .max_by_key(|(_, c)| *c)
        .filter(|(_, c)| c * 2 >= values.len())
        .map(|(raw, _)| raw)
        .unwrap_or_default()
}

#[tauri::command]
async fn lookup_single_track(
    app: AppHandle,
    input: LookupTrackInput,
    options: AutoTagOptions,
) -> Result<TrackLookupResult, String> {
    let opts = Arc::new(inject_credentials(&app, options));
    Ok(lookup::lookup_single(input, opts).await)
}

#[tauri::command]
async fn lookup_fingerprint_track(
    app: AppHandle,
    input: LookupTrackInput,
    options: AutoTagOptions,
) -> Result<TrackLookupResult, String> {
    let opts = Arc::new(inject_credentials(&app, options));
    Ok(lookup::lookup_fingerprint(input, opts).await)
}

#[tauri::command]
async fn lookup_batch_tracks(
    app: AppHandle,
    runs: State<'_, jobs::LookupRuns>,
    run_id: String,
    inputs: Vec<LookupTrackInput>,
    options: AutoTagOptions,
) -> Result<(), String> {
    let cancel = runs.begin(&run_id);
    let emit = {
        let app = app.clone();
        let run_id = run_id.clone();
        move |event: &str, payload: serde_json::Value| {
            let _ = app.emit(event, RunEvent { run_id: run_id.clone(), payload });
        }
    };
    let opts = Arc::new(inject_credentials(&app, options));
    let mut remaining_inputs: Vec<LookupTrackInput> = Vec::new();
    let mut release_matched_ids: HashSet<String> = HashSet::new();

    // Phase 1: Release-First Album Lookup for non-generic album folders (>= 2 tracks), unifying CD1/Disc 2/Side A/B subfolders
    if opts.search_mode == "albumFirst" {
        let mut groups: HashMap<String, Vec<LookupTrackInput>> = HashMap::new();
        let mut dir_order: Vec<String> = Vec::new();
        for inp in inputs {
            let dir_key = lookup::album_group_key(&inp.path);
            if !groups.contains_key(&dir_key) {
                dir_order.push(dir_key.clone());
            }
            groups.entry(dir_key).or_default().push(inp);
        }

        for dir_key in dir_order {
            if cancel.is_cancelled() {
                break;
            }
            let Some(group) = groups.remove(&dir_key) else {
                continue;
            };
            if group.len() < 2 {
                remaining_inputs.extend(group);
                continue;
            }

            let (folder_artist, folder_album) = lookup::parse_parent_folder(&group[0].path);
            let album_tags: Vec<String> = group.iter().map(|i| i.current.album.clone()).collect();
            let artist_tags: Vec<String> = group.iter().map(|i| i.current.artist.clone()).collect();
            let shared_album = dominant_non_empty_tag(&album_tags);
            let shared_artist = dominant_non_empty_tag(&artist_tags);
            let album_hint = if !shared_album.is_empty() {
                shared_album
            } else {
                folder_album
            };
            let artist_hint = if !shared_artist.is_empty() {
                shared_artist
            } else {
                folder_artist
            };

            if album_hint.is_empty() {
                remaining_inputs.extend(group);
                continue;
            }

            for inp in &group {
                emit("lookup-start", serde_json::json!(inp.id));
            }

            let mut per_disc_counts: HashMap<u32, usize> = HashMap::new();
            let mut has_multi_disc = false;
            for inp in &group {
                let q = lookup::extract_query(inp);
                if let Ok(d) = q.disc_number_hint.parse::<u32>() {
                    if d > 0 {
                        *per_disc_counts.entry(d).or_insert(0) += 1;
                        if d > 1 {
                            has_multi_disc = true;
                        }
                    }
                }
            }
            let disc_count = if per_disc_counts.len() > 1 || has_multi_disc {
                per_disc_counts.len().max(2)
            } else {
                1
            };

            let search = providers::fetch_releases_for_folder(
                &artist_hint,
                &album_hint,
                group.len(),
                &opts,
                disc_count,
                &per_disc_counts,
            );
            let Some(releases) = cancel.guard(search).await else {
                break;
            };

            let empty_art = HashMap::new();
            if let Some(folder_match) =
                providers::match_folder_to_releases(&group, &releases, &album_hint, &empty_art)
            {
                let shared_art = if opts.fetch_artwork {
                    if let Some(url) = &folder_match.release.artwork_url {
                        cancel.guard(lookup::fetch_artwork(url)).await.flatten()
                    } else {
                        None
                    }
                } else {
                    None
                };

                if cancel.is_cancelled() {
                    break;
                }
                for mut res in folder_match.matched_results {
                    if let Some(ref art) = shared_art {
                        if let Some(ref mut meta) = res.enriched_metadata {
                            meta.artwork = Some(art.clone());
                        }
                    }
                    release_matched_ids.insert(res.track_id.clone());
                    emit("lookup-complete", serde_json::json!(res));
                }

                for inp in group {
                    if !release_matched_ids.contains(&inp.id) {
                        remaining_inputs.push(inp);
                    }
                }
            } else {
                remaining_inputs.extend(group);
            }
        }
    } else {
        remaining_inputs = inputs;
    }

    if !cancel.is_cancelled() && !remaining_inputs.is_empty() {
        let concurrency = opts.max_concurrency.clamp(1, 16);
        let sem = Arc::new(Semaphore::new(concurrency));
        let inputs_for_consensus = remaining_inputs.clone();
        let mut tasks = Vec::with_capacity(remaining_inputs.len());
        for inp in remaining_inputs {
            let sem = sem.clone();
            let opts = opts.clone();
            let emit = emit.clone();
            let cancel = cancel.clone();

            tasks.push(tokio::spawn(async move {
                let _permit = cancel.guard(sem.acquire()).await?.ok()?;
                if cancel.is_cancelled() {
                    return None;
                }
                emit("lookup-start", serde_json::json!(inp.id));
                let result = cancel.guard(lookup::lookup_single(inp, opts)).await?;
                if cancel.is_cancelled() {
                    return None;
                }
                emit("lookup-complete", serde_json::json!(result));
                Some(result)
            }));
        }

        let mut collected_results = Vec::with_capacity(tasks.len());
        for t in tasks {
            if let Ok(Some(res)) = t.await {
                collected_results.push(res);
            }
        }

        if !cancel.is_cancelled() && collected_results.len() >= 2 {
            let consensus = lookup::apply_album_consensus(
                &inputs_for_consensus,
                &mut collected_results,
                &opts,
                true,
            );
            if let Some(changed) = cancel.guard(consensus).await {
                for idx in changed {
                    emit("lookup-consensus-update", serde_json::json!(collected_results[idx]));
                }
            }
        }
    }

    emit("lookup-finished", serde_json::json!(cancel.is_cancelled()));
    Ok(())
}

#[tauri::command]
fn get_credentials(app: AppHandle) -> StoredCredentials {
    credentials::load_credentials(&app)
}

#[tauri::command]
fn save_credentials(app: AppHandle, creds: StoredCredentials) -> Result<(), String> {
    credentials::save_credentials(&app, &creds)
}

#[tauri::command]
async fn test_discogs_token(token: String) -> Result<String, String> {
    providers::test_discogs_token(&token).await
}

#[tauri::command]
fn check_fpcalc_status() -> FpcalcStatus {
    providers::detect_fpcalc()
}

#[tauri::command]
async fn check_for_updates(app: AppHandle) -> UpdateCheckResult {
    let current = app.package_info().version.to_string();
    updater::check_for_updates(&current).await
}

#[tauri::command]
fn get_lookup_cache_stats() -> cache::LookupCacheStats {
    cache::shared().stats()
}

#[tauri::command]
async fn clear_lookup_cache() -> usize {
    let removed = tokio::task::spawn_blocking(|| cache::shared().clear())
        .await
        .unwrap_or(0);
    lookup::clear_artwork_cache().await;
    removed
}

#[tauri::command]
fn cancel_batch_lookup(runs: State<'_, jobs::LookupRuns>, run_id: String) {
    runs.cancel(&run_id);
}

/// Its own list of runs: looking for lyrics does not stop Auto-Tag
#[derive(Default)]
struct LyricsRuns(jobs::LookupRuns);

/// Lyrics requests at the same time; `RequestGate` keeps them below the limit of the service
const LYRICS_JOBS: usize = 4;

/// Sends a `lyrics-result` event when the search for a track starts and when it ends. Changes nothing.
#[tauri::command]
async fn fetch_lyrics(
    app: AppHandle,
    runs: State<'_, LyricsRuns>,
    run_id: String,
    inputs: Vec<LookupTrackInput>,
    options: lyrics::LyricsOptions,
    sources: lyrics::LyricsSources,
) -> Result<(), String> {
    let cancel = runs.0.begin(&run_id);
    let providers = Arc::new(sources.providers());
    let slots = Arc::new(Semaphore::new(LYRICS_JOBS));
    let mut handles = Vec::with_capacity(inputs.len());
    for input in inputs {
        let (app, run_id, cancel) = (app.clone(), run_id.clone(), cancel.clone());
        let (providers, slots) = (providers.clone(), slots.clone());
        handles.push(tokio::spawn(async move {
            let emit = |payload: lyrics::LyricsTrackResult| {
                let _ = app.emit("lyrics-result", RunEvent { run_id: run_id.clone(), payload });
            };
            let work = async {
                let _slot = slots.acquire().await;
                lyrics::fetch_for_track(&providers, &input, options, emit).await
            };
            if let Some(result) = cancel.guard(work).await {
                emit(result);
            }
        }));
    }
    for handle in handles {
        handle.await.map_err(|e| e.to_string())?;
    }
    Ok(())
}

#[tauri::command]
fn cancel_lyrics(runs: State<'_, LyricsRuns>, run_id: String) {
    runs.0.cancel(&run_id);
}

/// Everything the lyrics services have for a track, to pick another version by hand
#[tauri::command]
async fn search_lyrics(
    input: LookupTrackInput,
    sources: lyrics::LyricsSources,
    preference: lyrics::LyricsPreference,
) -> Result<Vec<lyrics::LyricsCandidate>, String> {
    lyrics::alternatives(&sources.providers(), &lyrics::LyricsQuery::from_track(&input), preference)
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn save_lyrics_files(
    inputs: Vec<lyrics::LyricsFileInput>,
    overwrite: bool,
) -> Result<Vec<lyrics::LyricsFileOutcome>, String> {
    tokio::task::spawn_blocking(move || lyrics::save_files(inputs, overwrite))
        .await
        .map_err(|e| e.to_string())
}

/// Reads a release from a Bandcamp link and suggests which file gets which track. Changes nothing.
#[tauri::command]
async fn load_bandcamp(url: String, inputs: Vec<LookupTrackInput>) -> Result<bandcamp::BandcampImport, String> {
    bandcamp::load(&url, &inputs).await.map_err(|e| e.to_string())
}

#[tauri::command]
async fn enrich_candidate(
    candidate: SearchCandidate,
    all_candidates: Vec<SearchCandidate>,
    fetch_artwork: bool,
) -> Result<AudioMetadata, String> {
    Ok(lookup::build_enriched_metadata(&candidate, &all_candidates, fetch_artwork, false).await)
}

#[tauri::command]
async fn search_covers(query: String) -> Result<Vec<CoverArtOption>, String> {
    Ok(lookup::search_cover_gallery(&query).await)
}

#[tauri::command]
async fn fetch_artwork_url(url: String) -> Result<Option<ArtworkPayload>, String> {
    Ok(lookup::fetch_artwork(&url).await)
}

#[tauri::command]
async fn load_artwork_file(path: String) -> Result<ArtworkPayload, String> {
    tokio::task::spawn_blocking(move || {
        let bytes = std::fs::read(&path).map_err(|e| format!("Failed to read image: {}", e))?;
        let (norm, mime) = audio::normalize_image_for_embedding(&bytes, 1200)
            .unwrap_or_else(|_| (bytes, String::new()));
        audio::build_artwork_payload(&norm, if mime.is_empty() { None } else { Some(&mime) })
            .ok_or_else(|| "Unsupported image format".into())
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
async fn rename_tracks(inputs: Vec<RenameTrackInput>) -> Result<Vec<RenameTrackOutcome>, String> {
    tokio::task::spawn_blocking(move || inputs.iter().map(audio::rename_track_file).collect())
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn preview_filename_to_tags(
    tracks: Vec<batch_tools::FilenameParseTrackInput>,
    pattern: String,
    overwrite_existing: bool,
) -> Result<Vec<batch_tools::FilenameParsePreviewItem>, String> {
    tokio::task::spawn_blocking(move || {
        batch_tools::preview_filename_to_tags(&tracks, &pattern, overwrite_existing)
    })
    .await
    .map_err(|e| e.to_string())
}

#[tauri::command]
async fn preview_batch_find_replace(
    tracks: Vec<batch_tools::BatchTextTrackInput>,
    options: batch_tools::BatchFindReplaceOptions,
) -> Result<batch_tools::BatchFindReplacePreview, String> {
    tokio::task::spawn_blocking(move || batch_tools::preview_batch_find_replace(&tracks, &options))
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn preview_organize_files(
    tracks: Vec<batch_tools::OrganizeTrackInput>,
    destination_root: String,
    template: String,
    collision_policy: batch_tools::CollisionPolicy,
) -> Result<Vec<batch_tools::OrganizePreviewItem>, String> {
    tokio::task::spawn_blocking(move || {
        batch_tools::preview_organize_files(&tracks, &destination_root, &template, collision_policy)
    })
    .await
    .map_err(|e| e.to_string())
}

#[tauri::command]
async fn execute_organize_files(
    request: batch_tools::OrganizeRequest,
) -> Result<batch_tools::OrganizeExecutionSummary, String> {
    tokio::task::spawn_blocking(move || batch_tools::execute_organize_files(&request))
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn preview_folder_renames(
    request: batch_tools::FolderRenameRequest,
) -> Result<Vec<batch_tools::FolderRenamePreviewItem>, String> {
    tokio::task::spawn_blocking(move || batch_tools::preview_folder_renames(&request))
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn execute_folder_renames(
    request: batch_tools::FolderRenameRequest,
) -> Result<batch_tools::FolderRenameSummary, String> {
    tokio::task::spawn_blocking(move || batch_tools::execute_folder_renames(&request))
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn render_tracklist_export(
    tracks: Vec<batch_tools::ExportTrackInput>,
    format: batch_tools::TracklistExportFormat,
) -> Result<String, String> {
    tokio::task::spawn_blocking(move || batch_tools::export_tracklist(&tracks, format))
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
async fn export_tracklist_to_file(
    tracks: Vec<batch_tools::ExportTrackInput>,
    format: batch_tools::TracklistExportFormat,
    output_path: String,
) -> Result<usize, String> {
    let count = tracks.len();
    tokio::task::spawn_blocking(move || {
        batch_tools::check_export_path(Path::new(&output_path), format)?;
        let content = batch_tools::export_file_content(&tracks, format);
        std::fs::write(&output_path, content.as_bytes()).map_err(|e| e.to_string())?;
        Ok(count)
    })
    .await
    .map_err(|e| e.to_string())?
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let app_paths = match paths::init_process_env() {
        Ok(app_paths) => app_paths,
        Err(message) => {
            paths::show_startup_error(&message);
            std::process::exit(1);
        }
    };

    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .setup(move |app| {
            let window_configs = app.config().app.windows.clone();
            for window_config in &window_configs {
                if window_config.create {
                    continue;
                }
                let mut builder =
                    tauri::WebviewWindowBuilder::from_config(app.handle(), window_config)?;
                if let Some(webview_dir) = app_paths.webview_dir() {
                    builder = builder.data_directory(webview_dir.to_path_buf());
                }
                builder.build()?;
            }
            Ok(())
        })
        .manage(jobs::LookupRuns::default())
        .manage(LyricsRuns::default())
        .invoke_handler(tauri::generate_handler![
            scan_audio_paths,
            load_tracks,
            save_tracks,
            lookup_single_track,
            lookup_fingerprint_track,
            lookup_batch_tracks,
            cancel_batch_lookup,
            fetch_lyrics,
            cancel_lyrics,
            search_lyrics,
            save_lyrics_files,
            load_bandcamp,
            enrich_candidate,
            search_covers,
            fetch_artwork_url,
            load_artwork_file,
            rename_tracks,
            preview_filename_to_tags,
            preview_batch_find_replace,
            preview_organize_files,
            execute_organize_files,
            preview_folder_renames,
            execute_folder_renames,
            render_tracklist_export,
            export_tracklist_to_file,
            get_credentials,
            save_credentials,
            test_discogs_token,
            check_fpcalc_status,
            check_for_updates,
            get_lookup_cache_stats,
            clear_lookup_cache,
        ])
        .build(tauri::generate_context!())
        .expect("error while running TagCraft")
        .run(|_, event| {
            if let tauri::RunEvent::Exit = event {
                cache::shared().flush_index();
            }
        });
}
