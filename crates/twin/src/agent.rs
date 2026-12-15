//! First-class agent control, QA sessions, action tracing, managed logs, and
//! reactive watching (`twin tap|swipe|type|key|button|session|trace|logs|wait|events`).

use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io::{BufRead, BufReader, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result, bail};
use clap::{Subcommand, ValueEnum};
use serde::{Deserialize, Serialize};
use twin_core::adb::Adb;

use crate::capture;

const CONTROL_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct MirroredDevice {
    pub side: String,
    pub kind: String,
    pub title: String,
    #[serde(default, rename = "isWatch")]
    pub is_watch: bool,
    pub id: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct WindowInfo {
    #[serde(skip)]
    pub socket: PathBuf,
    pub pid: u32,
    pub session: String,
    #[serde(rename = "sessionPath")]
    pub session_path: String,
    #[serde(rename = "namedSession")]
    pub named_session: bool,
    #[serde(rename = "inputAllowed")]
    pub input_allowed: bool,
    pub devices: Vec<MirroredDevice>,
}

#[derive(Debug, Clone, Subcommand)]
pub enum SessionCommand {
    /// Start a named QA session folder under ~/.local/state/twin/sessions/ and begin device log tails
    Start {
        /// Optional short name for the session subfolder (e.g. mainnet-qa)
        name: Option<String>,
        /// Filter iPhone syslog by process name (repeatable, e.g. --process Bitkit --process BitkitNotification)
        #[arg(long = "process")]
        processes: Vec<String>,
        /// Disable default iPhone syslog noise filters (-K -q) to capture raw kernel and system daemon logs
        #[arg(long)]
        raw_syslog: bool,
        /// Do not spawn background device log tails
        #[arg(long)]
        no_logs: bool,
        #[arg(long)]
        json: bool,
    },
    /// Stop the active QA session and its background log tails
    Stop {
        #[arg(long)]
        json: bool,
    },
    /// Show the active session, mirrored devices, latest screenshots, and log tails
    Status {
        #[arg(long)]
        json: bool,
    },
    /// List recorded sessions under ~/.local/state/twin/sessions/
    List {
        #[arg(long, default_value_t = 20)]
        limit: usize,
        #[arg(long)]
        json: bool,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, ValueEnum)]
pub enum ActorFilter {
    All,
    Human,
    Agent,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, ValueEnum)]
pub enum WaitFor {
    Any,
    Screen,
    Log,
    Action,
}

#[derive(Debug, Serialize, Deserialize)]
struct LogPidEntry {
    device: String,
    pid: u32,
    log_path: String,
    command: String,
}

/// Queries all open Twin Mirror windows for structured device/session info.
pub fn live_windows() -> Vec<WindowInfo> {
    let Some(folder) = capture::socket_folder() else {
        return Vec::new();
    };
    let mut windows = Vec::new();
    for socket in capture::sockets(&folder) {
        match capture::request(&socket, "info", Duration::from_secs(3)) {
            Ok(reply) => {
                if let Ok(json) = capture::parse_reply(&reply)
                    && let Ok(mut info) = serde_json::from_str::<WindowInfo>(&json)
                {
                    info.socket = socket;
                    windows.push(info);
                }
            }
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::ConnectionRefused | std::io::ErrorKind::NotFound
                ) =>
            {
                let _ = fs::remove_file(&socket);
            }
            Err(_) => {}
        }
    }
    windows
}

fn find_window_for_device(device: &str) -> Result<(WindowInfo, String)> {
    let windows = live_windows();
    if windows.is_empty() {
        bail!(
            "no Twin Mirror window is open: start one from the Twin menu bar app or `twin iphone mirror`"
        );
    }
    let selector = device.to_lowercase();
    for window in &windows {
        if selector == "auto" {
            if window.devices.len() == 1 {
                return Ok((window.clone(), window.devices[0].kind.clone()));
            }
            continue;
        }
        if let Some(found) = window.devices.iter().find(|d| {
            d.kind.eq_ignore_ascii_case(&selector)
                || (selector == "pixel" && d.kind == "android")
                || (selector == "ios" && d.kind == "iphone")
                || d.side.eq_ignore_ascii_case(&selector)
                || d.title.eq_ignore_ascii_case(&selector)
                || d.id
                    .as_deref()
                    .map(|id| id.eq_ignore_ascii_case(&selector))
                    .unwrap_or(false)
        }) {
            return Ok((window.clone(), found.kind.clone()));
        }
    }
    let available: Vec<String> = windows
        .iter()
        .flat_map(|w| {
            w.devices
                .iter()
                .map(|d| format!("{} ({})", d.kind, d.title))
        })
        .collect();
    bail!(
        "device '{device}' is not open in Twin Mirror (open: {})",
        if available.is_empty() {
            "none".to_string()
        } else {
            available.join(", ")
        }
    )
}

fn send_control(device: &str, command: &str) -> Result<()> {
    let (window, _) = find_window_for_device(device)?;
    let reply = capture::request(&window.socket, command, CONTROL_TIMEOUT)
        .context("talking to Twin Mirror")?;
    let msg = capture::parse_reply(&reply)?;
    if !msg.is_empty() {
        println!("{msg}");
    }
    Ok(())
}

/// Checks whether `dumpsys input` reports display 0 in `NonInteractiveDisplays`.
fn display_zero_is_non_interactive(dumpsys: &str) -> bool {
    let mut in_section = false;
    for line in dumpsys.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("NonInteractiveDisplays:") {
            let rest = rest.trim();
            if rest == "<none>" {
                return false;
            }
            if rest.split_whitespace().any(|tok| tok == "0") {
                return true;
            }
            in_section = true;
            continue;
        }
        if in_section {
            if trimmed == "0" {
                return true;
            }
            if trimmed.chars().all(|c| c.is_ascii_digit()) && !trimmed.is_empty() {
                continue;
            }
            break;
        }
    }
    false
}

/// Wear OS watches on a charger can stay awake (`mWakefulness=Awake`) while
/// moving Display 0 into `NonInteractiveDisplays`, causing InputDispatcher to
/// silently drop touches. A brief sleep/wakeup cycle restores interactivity.
fn ensure_watch_interactive(window: &WindowInfo, resolved: &str, adb_override: Option<PathBuf>) {
    let Some(serial) = window
        .devices
        .iter()
        .find(|d| d.kind == resolved && d.is_watch)
        .and_then(|d| d.id.as_deref())
    else {
        return;
    };
    let Ok(adb) = Adb::resolve(adb_override) else {
        return;
    };
    let Ok(out) = Command::new(adb.path())
        .args([
            "-s",
            serial,
            "shell",
            "dumpsys input | grep -A 4 NonInteractiveDisplays",
        ])
        .stdin(Stdio::null())
        .output()
    else {
        return;
    };
    let text = String::from_utf8_lossy(&out.stdout);
    if !display_zero_is_non_interactive(&text) {
        return;
    }
    let _ = Command::new(adb.path())
        .args([
            "-s",
            serial,
            "shell",
            "input keyevent KEYCODE_SLEEP; sleep 0.25; input keyevent KEYCODE_WAKEUP",
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
    thread::sleep(Duration::from_millis(250));
}

/// `twin tap <device> <x> <y> [--hold <ms>]`
pub fn tap(
    device: &str,
    x: f64,
    y: f64,
    hold_ms: Option<u64>,
    adb_override: Option<PathBuf>,
) -> Result<()> {
    let (window, resolved) = find_window_for_device(device)?;
    ensure_watch_interactive(&window, &resolved, adb_override);
    let cmd = match hold_ms {
        Some(ms) => format!("tap {resolved} {x} {y} {ms}"),
        None => format!("tap {resolved} {x} {y}"),
    };
    send_control(&resolved, &cmd)
}

/// `twin swipe <device> <x1> <y1> <x2> <y2> [--ms <duration>]`
pub fn swipe(
    device: &str,
    x1: f64,
    y1: f64,
    x2: f64,
    y2: f64,
    duration_ms: Option<u64>,
    adb_override: Option<PathBuf>,
) -> Result<()> {
    let (window, resolved) = find_window_for_device(device)?;
    ensure_watch_interactive(&window, &resolved, adb_override);
    let cmd = match duration_ms {
        Some(ms) => format!("swipe {resolved} {x1} {y1} {x2} {y2} {ms}"),
        None => format!("swipe {resolved} {x1} {y1} {x2} {y2}"),
    };
    send_control(&resolved, &cmd)
}

/// `twin type <device> <text>`
pub fn type_text(device: &str, text: &str) -> Result<()> {
    let (_, resolved) = find_window_for_device(device)?;
    let encoded = base64_encode(text.as_bytes());
    send_control(&resolved, &format!("type {resolved} {encoded}"))
}

/// `twin key <device> <name>`
pub fn key(device: &str, key_name: &str) -> Result<()> {
    let (_, resolved) = find_window_for_device(device)?;
    send_control(&resolved, &format!("key {resolved} {key_name}"))
}

/// `twin button <device> <home|back|lock>`
pub fn button(device: &str, name: &str) -> Result<()> {
    let (_, resolved) = find_window_for_device(device)?;
    send_control(&resolved, &format!("button {resolved} {name}"))
}

// MARK: Sessions

pub fn sessions_root() -> Result<PathBuf> {
    let folder = capture::socket_folder().context("HOME is not set")?;
    Ok(folder.join("sessions"))
}

pub fn active_session_dir(explicit: Option<&str>) -> Result<(String, PathBuf, bool)> {
    let root = sessions_root()?;
    if let Some(id) = explicit {
        let dir = root.join(id);
        if !dir.is_dir() {
            bail!("session '{id}' not found in {}", root.display());
        }
        return Ok((id.to_string(), dir, id != "live"));
    }
    let current = root.join("current");
    if let Ok(dest) = fs::read_link(&current) {
        let resolved = if dest.is_absolute() {
            dest
        } else {
            root.join(dest)
        };
        if resolved.is_dir() {
            let id = resolved
                .file_name()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_else(|| "current".to_string());
            return Ok((id, resolved, true));
        }
    }
    Ok(("live".to_string(), root.join("live"), false))
}

pub fn handle_session(cmd: &SessionCommand, adb_override: Option<PathBuf>) -> Result<()> {
    match cmd {
        SessionCommand::Start {
            name,
            processes,
            raw_syslog,
            no_logs,
            json,
        } => session_start(
            name.as_deref(),
            processes,
            *raw_syslog,
            *no_logs,
            *json,
            adb_override,
        ),
        SessionCommand::Stop { json } => session_stop(*json),
        SessionCommand::Status { json } => session_status(*json),
        SessionCommand::List { limit, json } => session_list(*limit, *json),
    }
}

fn session_start(
    name: Option<&str>,
    processes: &[String],
    raw_syslog: bool,
    no_logs: bool,
    json: bool,
    adb_override: Option<PathBuf>,
) -> Result<()> {
    let root = sessions_root()?;
    // Stop any previous named session's log tails cleanly before starting a new one
    if let Ok((_, prev_dir, true)) = active_session_dir(None) {
        stop_log_tails(&prev_dir);
    }

    let stamp = local_timestamp_slug();
    let id = match name.map(sanitize_slug).filter(|s| !s.is_empty()) {
        Some(slug) => format!("{stamp}_{slug}"),
        None => stamp,
    };
    let dir = root.join(&id);
    let screens_dir = dir.join("screens");
    let logs_dir = dir.join("logs");
    for d in [&root, &dir, &screens_dir, &logs_dir] {
        fs::create_dir_all(d).with_context(|| format!("creating {}", d.display()))?;
        set_owner_only_dir(d);
    }

    let current = root.join("current");
    let _ = fs::remove_file(&current);
    #[cfg(unix)]
    std::os::unix::fs::symlink(&id, &current)
        .with_context(|| format!("linking {}", current.display()))?;

    let windows = live_windows();
    // Save immediate baseline PNGs for every open pane so `latestScreenshots` is ready at once
    for window in &windows {
        let _ = capture::request(&window.socket, "snapshot", Duration::from_secs(5));
    }
    let devices: Vec<MirroredDevice> = windows
        .iter()
        .flat_map(|w| w.devices.iter().cloned())
        .collect();

    let ios_process_filter = normalize_process_filter(processes);
    let mut started_logs = Vec::new();
    if !no_logs {
        started_logs = start_log_tails(
            &logs_dir,
            &devices,
            adb_override,
            ios_process_filter.as_deref(),
            raw_syslog,
        );
        if !started_logs.is_empty() {
            let pids_path = dir.join("log-pids.json");
            let _ = fs::write(&pids_path, serde_json::to_vec_pretty(&started_logs)?);
        }
    }

    let now_unix = now_unix_secs();
    let meta = serde_json::json!({
        "id": id,
        "name": name,
        "startedUnix": now_unix,
        "path": dir.display().to_string(),
        "devices": devices,
        "logs": started_logs,
        "iosProcessFilter": ios_process_filter,
        "rawSyslog": raw_syslog,
    });
    fs::write(dir.join("meta.json"), serde_json::to_vec_pretty(&meta)?)?;

    // Record session_started marker in events.jsonl
    let marker = serde_json::json!({
        "unix": now_unix,
        "type": "session_started",
        "session": id,
        "name": name,
    });
    append_jsonl(&dir.join("events.jsonl"), &marker)?;

    if json {
        println!("{}", serde_json::to_string_pretty(&meta)?);
    } else {
        println!("Session started: {id}");
        println!("Folder: {}", dir.display());
        if devices.is_empty() {
            println!("Mirrored devices: none currently open");
        } else {
            let names: Vec<String> = devices
                .iter()
                .map(|d| format!("{} ({})", d.kind, d.title))
                .collect();
            println!("Mirrored devices: {}", names.join(", "));
        }
        if !started_logs.is_empty() {
            let logs: Vec<String> = started_logs
                .iter()
                .map(|l| format!("{} -> {}", l.device, l.log_path))
                .collect();
            println!("Log tails: {}", logs.join(", "));
        }
    }
    Ok(())
}

fn session_stop(json: bool) -> Result<()> {
    let root = sessions_root()?;
    let (id, dir, is_named) = active_session_dir(None)?;
    if !is_named {
        bail!(
            "no named QA session is active (rolling live trace continues while Twin Mirror is open)"
        );
    }

    let stopped = stop_log_tails(&dir);
    let now_unix = now_unix_secs();
    let marker = serde_json::json!({
        "unix": now_unix,
        "type": "session_stopped",
        "session": id,
    });
    let _ = append_jsonl(&dir.join("events.jsonl"), &marker);

    let current = root.join("current");
    let _ = fs::remove_file(&current);

    let events_count = count_lines(&dir.join("events.jsonl"));
    let screens_count = count_pngs(&dir.join("screens"));

    let summary = serde_json::json!({
        "id": id,
        "path": dir.display().to_string(),
        "stoppedUnix": now_unix,
        "events": events_count,
        "screenshots": screens_count,
        "stoppedLogTails": stopped,
    });
    if json {
        println!("{}", serde_json::to_string_pretty(&summary)?);
    } else {
        println!("Session stopped: {id}");
        println!("Folder: {}", dir.display());
        println!("Events: {events_count}, screenshots: {screens_count}");
    }
    Ok(())
}

fn session_status(json: bool) -> Result<()> {
    let (id, dir, is_named) = active_session_dir(None)?;
    let windows = live_windows();
    let devices: Vec<MirroredDevice> = windows
        .iter()
        .flat_map(|w| w.devices.iter().cloned())
        .collect();
    let events_count = count_lines(&dir.join("events.jsonl"));
    let latest_screens = list_latest_screens(&dir.join("screens"));
    let log_files = list_log_files(&dir.join("logs"));

    let out = serde_json::json!({
        "id": id,
        "named": is_named,
        "path": dir.display().to_string(),
        "events": events_count,
        "devices": devices,
        "latestScreenshots": latest_screens,
        "logs": log_files,
    });
    if json {
        println!("{}", serde_json::to_string_pretty(&out)?);
    } else {
        println!(
            "Active session: {} ({})",
            id,
            if is_named {
                "named QA session"
            } else {
                "rolling live"
            }
        );
        println!("Folder: {}", dir.display());
        println!("Events: {events_count}");
        if !devices.is_empty() {
            let names: Vec<String> = devices
                .iter()
                .map(|d| format!("{} ({})", d.kind, d.title))
                .collect();
            println!("Mirrored devices: {}", names.join(", "));
        }
        for (dev, path) in &latest_screens {
            println!("Latest {dev}: {path}");
        }
        for (dev, path) in &log_files {
            println!("Log {dev}: {path}");
        }
    }
    Ok(())
}

fn session_list(limit: usize, json: bool) -> Result<()> {
    let root = sessions_root()?;
    let (active_id, _, _) = active_session_dir(None)?;
    let mut entries = Vec::new();
    if let Ok(rd) = fs::read_dir(&root) {
        for entry in rd.flatten() {
            let name = entry.file_name().to_string_lossy().to_string();
            if name == "current" {
                continue;
            }
            let path = entry.path();
            if !path.is_dir() {
                continue;
            }
            let modified = entry
                .metadata()
                .and_then(|m| m.modified())
                .unwrap_or(UNIX_EPOCH);
            entries.push((name, path, modified));
        }
    }
    entries.sort_by_key(|a| std::cmp::Reverse(a.2));
    let items: Vec<serde_json::Value> = entries
        .into_iter()
        .take(limit)
        .map(|(name, path, _)| {
            serde_json::json!({
                "id": name,
                "active": name == active_id,
                "path": path.display().to_string(),
                "events": count_lines(&path.join("events.jsonl")),
                "screenshots": count_pngs(&path.join("screens")),
            })
        })
        .collect();

    if json {
        println!("{}", serde_json::to_string_pretty(&items)?);
    } else if items.is_empty() {
        println!("No sessions yet under {}", root.display());
    } else {
        for item in &items {
            let mark = if item["active"].as_bool() == Some(true) {
                "*"
            } else {
                " "
            };
            println!(
                "{mark} {}  events={}  screens={}  {}",
                item["id"].as_str().unwrap_or(""),
                item["events"].as_u64().unwrap_or(0),
                item["screenshots"].as_u64().unwrap_or(0),
                item["path"].as_str().unwrap_or("")
            );
        }
    }
    Ok(())
}

/// Extracts the stable hardware serial from either a USB serial (`48081JEAYW07ET`)
/// or a wireless TLS mDNS serial (`adb-48081JEAYW07ET-K6BYwT._adb-tls-connect._tcp`).
fn hardware_serial_key(serial: &str) -> String {
    if let Some(rest) = serial.strip_prefix("adb-")
        && let Some((hw, _)) = rest.split_once('-')
        && !hw.is_empty()
    {
        return hw.to_string();
    }
    serial.to_string()
}

/// Spawns a resilient ADB logcat tail that never hangs on `- waiting for device -`
/// and automatically follows a device when it switches between USB and Wi-Fi TLS serials.
fn spawn_resilient_adb_log_tail(
    adb_path: &str,
    serial: &str,
    stdout_file: File,
    stderr_file: File,
) -> std::io::Result<std::process::Child> {
    let hw = hardware_serial_key(serial);
    #[cfg(unix)]
    {
        const ADB_LOOP_SCRIPT: &str = r#"trap 'kill $child 2>/dev/null; exit 0' TERM INT
adb="$1"; orig="$2"; hw="$3"
while true; do
  cur=$("$adb" devices 2>/dev/null | awk -v o="$orig" -v h="$hw" '
    $2 == "device" {
      if ($1 == o) { exact = $1 }
      if ($1 == h) { usb = $1 }
      if (index($1, "adb-" h "-") == 1) { wifi = $1 }
    }
    END {
      if (exact != "") print exact;
      else if (usb != "") print usb;
      else if (wifi != "") print wifi;
    }')
  if [ -n "$cur" ]; then
    "$adb" -s "$cur" logcat -v time -T 1 &
    child=$!
    wait $child
  fi
  sleep 2
done"#;
        Command::new("/bin/sh")
            .args(["-c", ADB_LOOP_SCRIPT, "_", adb_path, serial, &hw])
            .stdin(Stdio::null())
            .stdout(Stdio::from(stdout_file))
            .stderr(Stdio::from(stderr_file))
            .spawn()
    }
    #[cfg(not(unix))]
    {
        let _ = hw;
        Command::new(adb_path)
            .args(["-s", serial, "logcat", "-v", "time", "-T", "1"])
            .stdin(Stdio::null())
            .stdout(Stdio::from(stdout_file))
            .stderr(Stdio::from(stderr_file))
            .spawn()
    }
}

const IPHONE_EMPTY_FILTER_NOTICE_SECS: u64 = 30;

/// Normalizes repeatable `--process` values (also splitting comma or pipe lists),
/// trimming whitespace and deduplicating while preserving order, into `idevicesyslog -p`'s
/// pipe-separated filter string.
fn normalize_process_filter(processes: &[String]) -> Option<String> {
    let mut unique = Vec::new();
    for entry in processes {
        for part in entry.split([',', '|']) {
            let trimmed = part.trim();
            if !trimmed.is_empty() && !unique.iter().any(|existing| existing == trimmed) {
                unique.push(trimmed.to_string());
            }
        }
    }
    if unique.is_empty() {
        None
    } else {
        Some(unique.join("|"))
    }
}

/// Builds the argument vector for `idevicesyslog`: always strips ANSI colors,
/// uses `-p` alone when a process filter is given (`idevicesyslog` rejects combining
/// `-p` with `-K` or `-q`), and otherwise applies `-K -q` unless `--raw-syslog` is set.
fn build_idevicesyslog_args(
    udid: &str,
    process_filter: Option<&str>,
    raw_syslog: bool,
) -> Vec<String> {
    let mut args = vec![
        "-u".to_string(),
        udid.to_string(),
        "--no-colors".to_string(),
    ];
    if let Some(filter) = process_filter {
        args.push("-p".to_string());
        args.push(filter.to_string());
    } else if !raw_syslog {
        args.push("-K".to_string());
        args.push("-q".to_string());
    }
    args
}

/// Spawns a resilient background `idevicesyslog` tail that auto-reconnects after a
/// brief USB drop, cleans up on SIGTERM, and — when `process_filter` is active —
/// appends a diagnostic notice to `log_path` if no matching log lines arrive within
/// `empty_notice_secs`.
fn spawn_resilient_iphone_log_tail(
    program: &str,
    args: &[String],
    log_path: &Path,
    process_filter: Option<&str>,
    empty_notice_secs: u64,
    stdout_file: File,
    stderr_file: File,
) -> std::io::Result<std::process::Child> {
    #[cfg(unix)]
    {
        const IPHONE_LOOP_SCRIPT: &str = r#"watchdog=""
child=""
trap 'kill $child $watchdog 2>/dev/null; exit 0' TERM INT
log_path="$1"
proc_filter="$2"
notice_secs="$3"
shift 3
if [ -n "$proc_filter" ] && [ "$notice_secs" -gt 0 ] 2>/dev/null; then
  (
    sleep "$notice_secs" &
    sp=$!
    trap 'kill $sp 2>/dev/null; exit 0' TERM INT
    wait $sp
    if ! grep -q -v -E '^(\[(connected|disconnected|twin)|[[:space:]]*$)' "$log_path" 2>/dev/null; then
      printf '[twin] notice: no iPhone syslog lines matched process filter "%s" after %ss — verify the app is running and emits unified logs (os.Logger), or restart the session with --raw-syslog\n' "$proc_filter" "$notice_secs" >> "$log_path"
    fi
  ) &
  watchdog=$!
fi
while true; do
  "$@" &
  child=$!
  wait $child
  sleep 2
done"#;
        let mut cmd = Command::new("/bin/sh");
        cmd.args([
            "-c",
            IPHONE_LOOP_SCRIPT,
            "_",
            &log_path.to_string_lossy(),
            process_filter.unwrap_or(""),
            &empty_notice_secs.to_string(),
            program,
        ]);
        cmd.args(args);
        cmd.stdin(Stdio::null())
            .stdout(Stdio::from(stdout_file))
            .stderr(Stdio::from(stderr_file));
        cmd.spawn()
    }
    #[cfg(not(unix))]
    {
        let _ = (log_path, process_filter, empty_notice_secs);
        Command::new(program)
            .args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::from(stdout_file))
            .stderr(Stdio::from(stderr_file))
            .spawn()
    }
}

fn start_log_tails(
    logs_dir: &Path,
    devices: &[MirroredDevice],
    adb_override: Option<PathBuf>,
    ios_process_filter: Option<&str>,
    raw_syslog: bool,
) -> Vec<LogPidEntry> {
    let adb = Adb::resolve(adb_override).ok();
    let mut entries = Vec::new();
    let mut seen_kinds = std::collections::HashSet::new();

    for dev in devices {
        if !seen_kinds.insert(dev.kind.clone()) {
            continue;
        }
        let log_path = logs_dir.join(format!("{}.log", dev.kind));
        let Ok(file) = OpenOptions::new().create(true).append(true).open(&log_path) else {
            continue;
        };
        let Ok(err_file) = file.try_clone() else {
            continue;
        };

        if dev.kind == "iphone" {
            let Some(udid) = dev.id.as_deref() else {
                continue;
            };
            let args = build_idevicesyslog_args(udid, ios_process_filter, raw_syslog);
            if let Ok(child) = spawn_resilient_iphone_log_tail(
                "idevicesyslog",
                &args,
                &log_path,
                ios_process_filter,
                IPHONE_EMPTY_FILTER_NOTICE_SECS,
                file,
                err_file,
            ) {
                entries.push(LogPidEntry {
                    device: dev.kind.clone(),
                    pid: child.id(),
                    log_path: log_path.display().to_string(),
                    command: format!("idevicesyslog {}", args.join(" ")),
                });
            }
        } else if let (Some(adb), Some(serial)) = (&adb, dev.id.as_deref()) {
            // `-T 1` starts from now so the session log begins cleanly at QA start
            let adb_str = adb.path().to_string_lossy().to_string();
            if let Ok(child) = spawn_resilient_adb_log_tail(&adb_str, serial, file, err_file) {
                entries.push(LogPidEntry {
                    device: dev.kind.clone(),
                    pid: child.id(),
                    log_path: log_path.display().to_string(),
                    command: format!("adb -s {serial} logcat -v time -T 1"),
                });
            }
        }
    }
    entries
}

fn stop_log_tails(session_dir: &Path) -> usize {
    let pids_path = session_dir.join("log-pids.json");
    let Ok(data) = fs::read(&pids_path) else {
        return 0;
    };
    let Ok(entries) = serde_json::from_slice::<Vec<LogPidEntry>>(&data) else {
        return 0;
    };
    let mut stopped = 0;
    for entry in entries {
        #[cfg(unix)]
        {
            let _ = Command::new("kill")
                .args(["-TERM", &entry.pid.to_string()])
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status();
            stopped += 1;
        }
    }
    let _ = fs::remove_file(&pids_path);
    stopped
}

// MARK: Trace, Logs, Events, Wait

pub fn trace(
    since: Option<&str>,
    actor: ActorFilter,
    device: Option<&str>,
    session: Option<&str>,
    limit: usize,
    json: bool,
) -> Result<()> {
    let (id, dir, _) = active_session_dir(session)?;
    let file = dir.join("events.jsonl");
    let min_unix = match since {
        Some(spec) => Some(now_unix_secs() - parse_duration_secs(spec)?),
        None => None,
    };

    let events = read_events(&file, min_unix, actor, device);
    let tail: Vec<serde_json::Value> = if events.len() > limit {
        events[events.len() - limit..].to_vec()
    } else {
        events
    };

    if json {
        println!("{}", serde_json::to_string_pretty(&tail)?);
    } else if tail.is_empty() {
        println!("No events in session '{id}' matching filters");
    } else {
        for ev in &tail {
            println!("{}", format_trace_line(ev));
        }
    }
    Ok(())
}

pub fn logs(
    device: Option<&str>,
    tail: usize,
    pattern: Option<&str>,
    session: Option<&str>,
    adb_override: Option<PathBuf>,
) -> Result<()> {
    let (_, dir, _) = active_session_dir(session)?;
    let logs_dir = dir.join("logs");
    let available = list_log_files(&logs_dir);

    let chosen = match device {
        Some(target) => {
            let norm = normalize_device_alias(target);
            available
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case(&norm))
                .map(|(_, p)| PathBuf::from(p))
        }
        None => {
            if available.len() == 1 {
                Some(PathBuf::from(&available[0].1))
            } else {
                available
                    .iter()
                    .find(|(k, _)| k == "android")
                    .or_else(|| available.first())
                    .map(|(_, p)| PathBuf::from(p))
            }
        }
    };

    let lines: Vec<String> = if let Some(path) = chosen {
        let text =
            fs::read_to_string(&path).with_context(|| format!("reading {}", path.display()))?;
        text.lines().map(str::to_string).collect()
    } else {
        // Fallback: live adb logcat dump if an Android/Watch device is connected
        let windows = live_windows();
        let target_norm = device.map(normalize_device_alias);
        let serial = windows
            .iter()
            .flat_map(|w| w.devices.iter())
            .find(|d| {
                d.kind != "iphone"
                    && target_norm
                        .as_deref()
                        .map(|t| d.kind.eq_ignore_ascii_case(t))
                        .unwrap_or(true)
            })
            .and_then(|d| d.id.clone());
        if let Some(serial) = serial {
            let adb = Adb::resolve(adb_override)?;
            let out = Command::new(adb.path())
                .args([
                    "-s",
                    &serial,
                    "logcat",
                    "-d",
                    "-v",
                    "time",
                    "-t",
                    &tail.max(200).to_string(),
                ])
                .stdin(Stdio::null())
                .output()
                .context("running adb logcat")?;
            String::from_utf8_lossy(&out.stdout)
                .lines()
                .map(str::to_string)
                .collect()
        } else {
            bail!(
                "no session log file found in {} (start a QA session with `twin session start` to stream device logs)",
                logs_dir.display()
            );
        }
    };

    let filtered: Vec<&String> = lines
        .iter()
        .filter(|line| match pattern {
            Some(pat) => matches_pattern(line, pat),
            None => true,
        })
        .collect();

    let start = filtered.len().saturating_sub(tail);
    for line in &filtered[start..] {
        println!("{line}");
    }
    Ok(())
}

pub fn events(
    device: Option<&str>,
    since: Option<&str>,
    follow: bool,
    session: Option<&str>,
) -> Result<()> {
    let (_, dir, _) = active_session_dir(session)?;
    let file = dir.join("events.jsonl");
    let min_unix = match since {
        Some(spec) => Some(now_unix_secs() - parse_duration_secs(spec)?),
        None => None,
    };

    let mut offset = 0u64;
    if file.exists() {
        let initial = read_events(&file, min_unix, ActorFilter::All, device);
        for ev in initial {
            println!("{}", serde_json::to_string(&ev)?);
        }
        offset = fs::metadata(&file).map(|m| m.len()).unwrap_or(0);
    }

    if !follow {
        return Ok(());
    }

    loop {
        if let Ok(new_lines) = read_new_lines(&file, &mut offset) {
            for line in new_lines {
                if let Ok(ev) = serde_json::from_str::<serde_json::Value>(&line)
                    && event_matches_device(&ev, device)
                {
                    println!("{}", serde_json::to_string(&ev)?);
                }
            }
        }
        thread::sleep(Duration::from_millis(150));
    }
}

/// Blocks until a screen settles, a log line matches, or an action happens.
pub fn wait_for_event(
    device: Option<&str>,
    wait_for: WaitFor,
    pattern: Option<&str>,
    timeout_secs: u64,
    session: Option<&str>,
    json: bool,
) -> Result<()> {
    let (session_id, dir, _) = active_session_dir(session)?;
    let events_file = dir.join("events.jsonl");
    let logs_dir = dir.join("logs");
    let screens_dir = dir.join("screens");

    let mut event_offset = fs::metadata(&events_file).map(|m| m.len()).unwrap_or(0);
    let mut log_offsets: HashMap<String, (PathBuf, u64)> = HashMap::new();
    for (dev_name, path_str) in list_log_files(&logs_dir) {
        if let Some(target) = device {
            let norm = normalize_device_alias(target);
            if norm != "both" && !dev_name.eq_ignore_ascii_case(&norm) {
                continue;
            }
        }
        let path = PathBuf::from(&path_str);
        let len = fs::metadata(&path).map(|m| m.len()).unwrap_or(0);
        log_offsets.insert(dev_name, (path, len));
    }

    let effective_log_pattern = pattern.or(if matches!(wait_for, WaitFor::Log) {
        Some("FATAL|Exception|Error|crash|panic")
    } else {
        None
    });

    let deadline = Instant::now() + Duration::from_secs(timeout_secs.max(1));
    let mut recent_actions: Vec<serde_json::Value> = Vec::new();
    let mut new_log_lines: Vec<serde_json::Value> = Vec::new();

    while Instant::now() < deadline {
        // 1. Check events.jsonl for screen_changed / action
        if let Ok(lines) = read_new_lines(&events_file, &mut event_offset) {
            for line in lines {
                let Ok(ev) = serde_json::from_str::<serde_json::Value>(&line) else {
                    continue;
                };
                if !event_matches_device(&ev, device) {
                    continue;
                }
                let ev_type = ev
                    .get("type")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                if ev_type == "action" {
                    recent_actions.push(ev.clone());
                }
                let triggered = match wait_for {
                    WaitFor::Screen | WaitFor::Any => ev_type == "screen_changed",
                    WaitFor::Action => ev_type == "action",
                    WaitFor::Log => false,
                };
                if triggered {
                    // Drain any freshly arrived log lines for context
                    collect_log_deltas(&mut log_offsets, effective_log_pattern, &mut new_log_lines);
                    return print_wait_result(
                        &session_id,
                        &ev_type,
                        Some(ev),
                        &recent_actions,
                        &new_log_lines,
                        &screens_dir,
                        false,
                        json,
                    );
                }
            }
        }

        // 2. Check managed device logs for matches
        if matches!(wait_for, WaitFor::Log | WaitFor::Any)
            && let Some(pat) = effective_log_pattern
        {
            let matched_before = new_log_lines.len();
            collect_log_deltas(&mut log_offsets, Some(pat), &mut new_log_lines);
            if new_log_lines.len() > matched_before {
                let trigger = new_log_lines[matched_before].clone();
                return print_wait_result(
                    &session_id,
                    "log_match",
                    Some(trigger),
                    &recent_actions,
                    &new_log_lines,
                    &screens_dir,
                    false,
                    json,
                );
            }
        }

        thread::sleep(Duration::from_millis(150));
    }

    print_wait_result(
        &session_id,
        "timeout",
        None,
        &recent_actions,
        &new_log_lines,
        &screens_dir,
        true,
        json,
    )
}

#[allow(clippy::too_many_arguments)]
fn print_wait_result(
    session_id: &str,
    trigger_kind: &str,
    trigger: Option<serde_json::Value>,
    recent_actions: &[serde_json::Value],
    log_matches: &[serde_json::Value],
    screens_dir: &Path,
    timed_out: bool,
    json: bool,
) -> Result<()> {
    let latest_screens = list_latest_screens(screens_dir);
    let payload = serde_json::json!({
        "session": session_id,
        "timedOut": timed_out,
        "trigger": trigger_kind,
        "event": trigger,
        "recentActions": recent_actions,
        "logMatches": log_matches,
        "latestScreenshots": latest_screens,
    });
    if json {
        println!("{}", serde_json::to_string_pretty(&payload)?);
    } else if timed_out {
        println!("timeout (no matching event in session '{session_id}')");
    } else {
        if let Some(ev) = &payload["event"].as_object() {
            println!(
                "event: {}",
                format_trace_line(&serde_json::Value::Object((*ev).clone()))
            );
        } else {
            println!("event: {trigger_kind}");
        }
        for (dev, path) in &latest_screens {
            println!("latest {dev}: {path}");
        }
        for act in recent_actions {
            println!("action: {}", format_trace_line(act));
        }
        for log in log_matches {
            println!(
                "log [{}]: {}",
                log["device"].as_str().unwrap_or(""),
                log["line"].as_str().unwrap_or("")
            );
        }
    }
    Ok(())
}

fn collect_log_deltas(
    log_offsets: &mut HashMap<String, (PathBuf, u64)>,
    pattern: Option<&str>,
    out: &mut Vec<serde_json::Value>,
) {
    for (dev, (path, offset)) in log_offsets.iter_mut() {
        if let Ok(lines) = read_new_lines(path, offset) {
            for line in lines {
                let keep = match pattern {
                    Some(pat) => matches_pattern(&line, pat),
                    None => false,
                };
                if keep {
                    out.push(serde_json::json!({
                        "type": "log_match",
                        "device": dev,
                        "line": line,
                    }));
                }
            }
        }
    }
}

// MARK: Helpers

fn read_events(
    file: &Path,
    min_unix: Option<f64>,
    actor: ActorFilter,
    device: Option<&str>,
) -> Vec<serde_json::Value> {
    let Ok(f) = File::open(file) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for line in BufReader::new(f).lines().map_while(Result::ok) {
        let Ok(ev) = serde_json::from_str::<serde_json::Value>(&line) else {
            continue;
        };
        if let Some(min_ts) = min_unix
            && let Some(unix) = ev.get("unix").and_then(|v| v.as_f64())
            && unix < min_ts
        {
            continue;
        }
        if !event_matches_device(&ev, device) {
            continue;
        }
        if actor != ActorFilter::All {
            let ev_actor = ev.get("actor").and_then(|v| v.as_str());
            let want = match actor {
                ActorFilter::Human => "human",
                ActorFilter::Agent => "agent",
                ActorFilter::All => "",
            };
            if ev_actor != Some(want) {
                continue;
            }
        }
        out.push(ev);
    }
    out
}

fn event_matches_device(ev: &serde_json::Value, device: Option<&str>) -> bool {
    let Some(target) = device else {
        return true;
    };
    let norm = normalize_device_alias(target);
    if norm == "both" {
        return true;
    }
    ev.get("device")
        .and_then(|v| v.as_str())
        .map(|d| d.eq_ignore_ascii_case(&norm))
        .unwrap_or(false)
}

fn normalize_device_alias(raw: &str) -> String {
    match raw.to_lowercase().as_str() {
        "pixel" => "android".to_string(),
        "ios" => "iphone".to_string(),
        other => other.to_string(),
    }
}

fn read_new_lines(path: &Path, offset: &mut u64) -> Result<Vec<String>> {
    let Ok(mut file) = File::open(path) else {
        return Ok(Vec::new());
    };
    let len = file.metadata()?.len();
    if len < *offset {
        *offset = 0; // truncated/rotated
    }
    if len == *offset {
        return Ok(Vec::new());
    }
    file.seek(SeekFrom::Start(*offset))?;
    let mut reader = BufReader::new(file);
    let mut lines = Vec::new();
    let mut line = String::new();
    while reader.read_line(&mut line)? > 0 {
        *offset += line.len() as u64;
        let trimmed = line.trim_end_matches(&['\r', '\n'][..]);
        if !trimmed.is_empty() {
            lines.push(trimmed.to_string());
        }
        line.clear();
    }
    Ok(lines)
}

pub fn format_trace_line(ev: &serde_json::Value) -> String {
    let ts = ev
        .get("ts")
        .and_then(|v| v.as_str())
        .and_then(|s| s.split('T').nth(1))
        .map(|s| s.trim_end_matches('Z'))
        .unwrap_or("");
    let ev_type = ev.get("type").and_then(|v| v.as_str()).unwrap_or("event");
    let dev = ev.get("device").and_then(|v| v.as_str()).unwrap_or("");

    match ev_type {
        "action" => {
            let actor = ev
                .get("actor")
                .and_then(|v| v.as_str())
                .unwrap_or("?")
                .to_uppercase();
            let kind = ev.get("kind").and_then(|v| v.as_str()).unwrap_or("");
            let detail = match kind {
                "tap" => format!(
                    "({:.3},{:.3})",
                    ev["x"].as_f64().unwrap_or(0.0),
                    ev["y"].as_f64().unwrap_or(0.0)
                ),
                "swipe" => format!(
                    "({:.2},{:.2})->({:.2},{:.2})",
                    ev["x1"].as_f64().unwrap_or(0.0),
                    ev["y1"].as_f64().unwrap_or(0.0),
                    ev["x2"].as_f64().unwrap_or(0.0),
                    ev["y2"].as_f64().unwrap_or(0.0)
                ),
                "type" => format!("{:?}", ev["text"].as_str().unwrap_or("")),
                "key" => ev["key"].as_str().unwrap_or("").to_string(),
                "button" => ev["button"].as_str().unwrap_or("").to_string(),
                "clipboard" => ev["command"].as_str().unwrap_or("").to_string(),
                _ => String::new(),
            };
            format!("{ts} [{actor}] {dev} {kind} {detail}")
                .trim()
                .to_string()
        }
        "screen_changed" => {
            let diff = ev["diff"].as_f64().unwrap_or(0.0);
            let shot = ev["screenshot"].as_str().unwrap_or("");
            format!("{ts} [SCREEN] {dev} changed ({:.1}%) {shot}", diff * 100.0)
        }
        "log_match" => {
            let line = ev["line"].as_str().unwrap_or("");
            format!("[LOG] {dev} {line}")
        }
        other => format!("{ts} [{other}] {dev}").trim().to_string(),
    }
}

/// Parses a short human duration like `30s`, `2m`, `1h`, or bare seconds `60`.
pub fn parse_duration_secs(spec: &str) -> Result<f64> {
    let s = spec.trim().to_lowercase();
    if let Some(num) = s.strip_suffix("ms") {
        return Ok(num.parse::<f64>().context("invalid duration")? / 1000.0);
    }
    if let Some(num) = s.strip_suffix('s') {
        return num.parse::<f64>().context("invalid duration");
    }
    if let Some(num) = s.strip_suffix('m') {
        return Ok(num.parse::<f64>().context("invalid duration")? * 60.0);
    }
    if let Some(num) = s.strip_suffix('h') {
        return Ok(num.parse::<f64>().context("invalid duration")? * 3600.0);
    }
    s.parse::<f64>()
        .with_context(|| format!("invalid duration '{spec}' (use e.g. 30s, 2m, 1h)"))
}

/// Case-insensitive substring match supporting `|` alternation (e.g. `error|exception|payment`).
pub fn matches_pattern(line: &str, pattern: &str) -> bool {
    let hay = line.to_lowercase();
    pattern
        .split('|')
        .map(str::trim)
        .filter(|p| !p.is_empty())
        .any(|needle| hay.contains(&needle.to_lowercase()))
}

pub fn base64_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        out.push(if chunk.len() > 1 {
            TABLE[((n >> 6) & 63) as usize] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            TABLE[(n & 63) as usize] as char
        } else {
            '='
        });
    }
    out
}

fn sanitize_slug(input: &str) -> String {
    input
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c.to_ascii_lowercase()
            } else {
                '-'
            }
        })
        .collect::<String>()
        .trim_matches('-')
        .to_string()
}

fn local_timestamp_slug() -> String {
    if let Ok(out) = Command::new("date").arg("+%Y-%m-%d_%H-%M-%S").output() {
        let s = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if !s.is_empty() {
            return s;
        }
    }
    format!("session-{}", now_unix_secs() as u64)
}

fn now_unix_secs() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

fn append_jsonl(path: &Path, value: &serde_json::Value) -> Result<()> {
    use std::io::Write;
    let mut file = OpenOptions::new().create(true).append(true).open(path)?;
    writeln!(file, "{}", serde_json::to_string(value)?)?;
    Ok(())
}

fn count_lines(path: &Path) -> usize {
    let Ok(f) = File::open(path) else {
        return 0;
    };
    BufReader::new(f).lines().count()
}

fn count_pngs(dir: &Path) -> usize {
    let Ok(rd) = fs::read_dir(dir) else {
        return 0;
    };
    rd.flatten()
        .filter(|e| {
            let name = e.file_name().to_string_lossy().to_string();
            name.ends_with(".png") && !name.starts_with("latest-")
        })
        .count()
}

fn list_latest_screens(screens_dir: &Path) -> Vec<(String, String)> {
    let Ok(rd) = fs::read_dir(screens_dir) else {
        return Vec::new();
    };
    let mut items: Vec<(String, String)> = rd
        .flatten()
        .filter_map(|e| {
            let name = e.file_name().to_string_lossy().to_string();
            let dev = name.strip_prefix("latest-")?.strip_suffix(".png")?;
            Some((dev.to_string(), e.path().display().to_string()))
        })
        .collect();
    items.sort_by(|a, b| a.0.cmp(&b.0));
    items
}

fn list_log_files(logs_dir: &Path) -> Vec<(String, String)> {
    let Ok(rd) = fs::read_dir(logs_dir) else {
        return Vec::new();
    };
    let mut items: Vec<(String, String)> = rd
        .flatten()
        .filter_map(|e| {
            let name = e.file_name().to_string_lossy().to_string();
            let dev = name.strip_suffix(".log")?;
            Some((dev.to_string(), e.path().display().to_string()))
        })
        .collect();
    items.sort_by(|a, b| a.0.cmp(&b.0));
    items
}

#[cfg(unix)]
fn set_owner_only_dir(path: &Path) {
    use std::os::unix::fs::PermissionsExt;
    let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o700));
}

#[cfg(not(unix))]
fn set_owner_only_dir(_: &Path) {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_durations() {
        assert!((parse_duration_secs("30s").unwrap() - 30.0).abs() < 1e-6);
        assert!((parse_duration_secs("2m").unwrap() - 120.0).abs() < 1e-6);
        assert!((parse_duration_secs("1h").unwrap() - 3600.0).abs() < 1e-6);
        assert!((parse_duration_secs("500ms").unwrap() - 0.5).abs() < 1e-6);
        assert!((parse_duration_secs("45").unwrap() - 45.0).abs() < 1e-6);
        assert!(parse_duration_secs("nope").is_err());
    }

    #[test]
    fn encodes_base64() {
        assert_eq!(base64_encode(b""), "");
        assert_eq!(base64_encode(b"f"), "Zg==");
        assert_eq!(base64_encode(b"fo"), "Zm8=");
        assert_eq!(base64_encode(b"foo"), "Zm9v");
        assert_eq!(base64_encode(b"hello world"), "aGVsbG8gd29ybGQ=");
    }

    #[test]
    fn matches_case_insensitive_alternations() {
        assert!(matches_pattern("Payment Failed: timeout", "error|failed"));
        assert!(!matches_pattern("Payment succeeded", "error|failed"));
    }

    #[test]
    fn formats_human_and_agent_trace_lines_distinctly() {
        let h = serde_json::json!({
            "ts": "2026-12-09T19:55:01.123Z",
            "type": "action",
            "actor": "human",
            "device": "watch",
            "kind": "tap",
            "x": 0.5,
            "y": 0.75
        });
        let a = serde_json::json!({
            "ts": "2026-12-09T19:55:02.000Z",
            "type": "action",
            "actor": "agent",
            "device": "iphone",
            "kind": "type",
            "text": "1000"
        });
        assert!(format_trace_line(&h).contains("[HUMAN] watch tap (0.500,0.750)"));
        assert!(format_trace_line(&a).contains("[AGENT] iphone type \"1000\""));
    }

    #[test]
    fn detects_non_interactive_display_zero() {
        assert!(!display_zero_is_non_interactive(
            "  NonInteractiveDisplays: <none>\n  Configuration:\n"
        ));
        assert!(display_zero_is_non_interactive(
            "  NonInteractiveDisplays:\n    0\n    14\n  Configuration:\n"
        ));
        assert!(!display_zero_is_non_interactive(
            "  NonInteractiveDisplays:\n    14\n  Configuration:\n"
        ));
    }

    #[test]
    fn extracts_hardware_serial_from_usb_and_wifi_tls_serials() {
        assert_eq!(hardware_serial_key("48081JEAYW07ET"), "48081JEAYW07ET");
        assert_eq!(
            hardware_serial_key("adb-48081JEAYW07ET-K6BYwT._adb-tls-connect._tcp"),
            "48081JEAYW07ET"
        );
        assert_eq!(
            hardware_serial_key("192.168.68.70:43683"),
            "192.168.68.70:43683"
        );
    }

    #[test]
    fn normalizes_and_builds_idevicesyslog_args() {
        assert_eq!(normalize_process_filter(&[]), None);
        assert_eq!(
            normalize_process_filter(&[
                "Bitkit".to_string(),
                " BitkitNotification , Bitkit ".to_string(),
                "BitkitWidget|BitkitNotification".to_string(),
            ]),
            Some("Bitkit|BitkitNotification|BitkitWidget".to_string())
        );

        assert_eq!(
            build_idevicesyslog_args("UDID1", None, false),
            vec!["-u", "UDID1", "--no-colors", "-K", "-q"]
        );
        assert_eq!(
            build_idevicesyslog_args("UDID1", Some("Bitkit|BitkitNotification"), false),
            vec![
                "-u",
                "UDID1",
                "--no-colors",
                "-p",
                "Bitkit|BitkitNotification"
            ]
        );
        assert_eq!(
            build_idevicesyslog_args("UDID1", None, true),
            vec!["-u", "UDID1", "--no-colors"]
        );
        assert_eq!(
            build_idevicesyslog_args("UDID1", Some("Bitkit"), true),
            vec!["-u", "UDID1", "--no-colors", "-p", "Bitkit"]
        );
    }

    #[cfg(unix)]
    #[test]
    fn iphone_log_tail_emits_notice_only_when_no_filtered_lines_arrive() {
        let dir = std::env::temp_dir().join(format!("twin-ios-log-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        // Case 1: Only the [connected:...] banner arrives -> notice emitted after 1s
        let empty_log = dir.join("empty.log");
        let f1 = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&empty_log)
            .unwrap();
        let f1_err = f1.try_clone().unwrap();
        let mut c1 = spawn_resilient_iphone_log_tail(
            "/bin/sh",
            &[
                "-c".to_string(),
                "echo '[connected:UDID1]'; sleep 5".to_string(),
            ],
            &empty_log,
            Some("Bitkit|BitkitNotification"),
            1,
            f1,
            f1_err,
        )
        .unwrap();
        thread::sleep(Duration::from_millis(1500));
        let _ = Command::new("kill")
            .args(["-TERM", &c1.id().to_string()])
            .status();
        let _ = c1.wait();
        let empty_text = fs::read_to_string(&empty_log).unwrap();
        assert!(
            empty_text.contains("[twin] notice: no iPhone syslog lines matched process filter \"Bitkit|BitkitNotification\" after 1s"),
            "expected empty-filter notice, got: {empty_text}"
        );

        // Case 2: A real app log line arrives -> no notice emitted
        let active_log = dir.join("active.log");
        let f2 = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&active_log)
            .unwrap();
        let f2_err = f2.try_clone().unwrap();
        let mut c2 = spawn_resilient_iphone_log_tail(
            "/bin/sh",
            &[
                "-c".to_string(),
                "echo '[connected:UDID1]'; echo 'Dec 15 17:00:00 Bitkit[123] <Notice>: hello'; sleep 5".to_string(),
            ],
            &active_log,
            Some("Bitkit"),
            1,
            f2,
            f2_err,
        )
        .unwrap();
        thread::sleep(Duration::from_millis(1500));
        let _ = Command::new("kill")
            .args(["-TERM", &c2.id().to_string()])
            .status();
        let _ = c2.wait();
        let active_text = fs::read_to_string(&active_log).unwrap();
        assert!(active_text.contains("Bitkit[123] <Notice>: hello"));
        assert!(
            !active_text.contains("[twin] notice:"),
            "unexpected notice when real lines arrived: {active_text}"
        );

        let _ = fs::remove_dir_all(&dir);
    }
}
