mod agent;
mod capture;
mod ui;
mod ui_tree;

use std::collections::HashSet;
use std::env;
use std::io;
use std::path::PathBuf;
use std::process::{Child, Command as ProcessCommand, ExitCode, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use clap::{CommandFactory, Parser, Subcommand, ValueEnum};
use clap_complete::Shell;
use serde::Serialize;
use twin_core::adb::{self, Adb};
use twin_core::dmb::{Dmb, Iphone};
use twin_core::pairing_flow::{self, AlreadyConnectedChoice, PairingEvent, PairingFlowDelegate};
use twin_core::scrcpy::{
    DEFAULT_WINDOW_HEIGHT, DEFAULT_WINDOW_WIDTH, Scrcpy, ScrcpyDiagnostics, ScrcpyOptions,
    ScrcpyRunMode,
};

const BINARY_NAME: &str = "twin";
/// The longest wait a flag can ask for, a day: `Instant::now()` plus a
/// larger one can overflow and panic
const MAX_WAIT_SECONDS: u64 = 24 * 60 * 60;
const APP_BINARY_NAME: &str = "twin-app";
use twin_core::bundle::installed_bundles;

#[derive(Debug, Parser)]
#[command(
    name = "twin",
    version,
    about = "Twin: pair Android phones over Wi-Fi with a QR code, and mirror Android phones and iPhones."
)]
struct Args {
    #[command(subcommand)]
    command: Option<CliCommand>,

    #[arg(long, value_name = "PATH", help = "Path to adb")]
    adb: Option<PathBuf>,

    #[arg(long, value_name = "PATH", help = "Path to scrcpy")]
    scrcpy: Option<PathBuf>,

    #[arg(
        long,
        default_value_t = 60,
        value_name = "SECONDS",
        value_parser = clap::value_parser!(u64).range(..=MAX_WAIT_SECONDS),
        help = "How long to wait for phone pairing and connection discovery"
    )]
    timeout: u64,

    #[arg(long, help = "Skip checking for scrcpy before launching it")]
    no_scrcpy_check: bool,

    #[arg(long, help = "Kill and restart the local ADB server before pairing")]
    reset_adb: bool,

    #[arg(
        long,
        conflicts_with_all = ["background", "foreground", "stable"],
        help = "Connect or pair a phone without starting scrcpy or showing the scrcpy menu"
    )]
    connect_only: bool,

    #[arg(
        long,
        conflicts_with = "foreground",
        help = "Start scrcpy without waiting for it and skip the menu"
    )]
    background: bool,

    #[arg(
        long,
        conflicts_with = "background",
        help = "Start scrcpy and wait until it exits, then skip the menu"
    )]
    foreground: bool,

    #[arg(
        long,
        help = "Use scrcpy's regular decorated window instead of a borderless Pixel-style window"
    )]
    plain_window: bool,

    #[arg(long, help = "Keep the scrcpy window above other windows")]
    always_on_top: bool,

    #[arg(
        long,
        default_value = "Android",
        value_name = "TEXT",
        help = "Window title passed to scrcpy"
    )]
    window_title: String,

    #[arg(
        long,
        default_value_t = DEFAULT_WINDOW_WIDTH,
        value_name = "POINTS",
        help = "Initial scrcpy window width; use 0 for scrcpy's automatic size"
    )]
    window_width: u32,

    #[arg(
        long,
        default_value_t = DEFAULT_WINDOW_HEIGHT,
        value_name = "POINTS",
        help = "Initial scrcpy window height; use 0 for scrcpy's automatic size"
    )]
    window_height: u32,

    #[arg(
        long,
        help = "Keep supervising wireless ADB and reconnect when the transport drops"
    )]
    watch: bool,

    #[arg(
        long,
        help = "Convenience mode: start scrcpy, watch reconnect, keep awake and Wi-Fi diagnostics"
    )]
    stable: bool,

    #[arg(
        long,
        default_value_t = 5,
        value_name = "SECONDS",
        value_parser = clap::value_parser!(u64).range(..=MAX_WAIT_SECONDS),
        help = "Seconds between ADB keepalive checks in watch mode"
    )]
    keepalive_interval: u64,

    #[arg(
        long,
        default_value_t = 2,
        value_name = "COUNT",
        help = "Consecutive failed keepalives before reconnecting"
    )]
    keepalive_failures: u8,

    #[arg(
        long,
        help = "Ask Android to keep the screen awake even when not launching scrcpy"
    )]
    keep_screen_awake: bool,

    #[arg(
        long,
        value_name = "SERIAL",
        help = "Use a specific connected ADB device serial instead of prompting"
    )]
    device_serial: Option<String>,

    #[arg(long, help = "Print Wi-Fi status after connecting and when it changes")]
    wifi_doctor: bool,
}

#[derive(Debug, Clone, Subcommand)]
enum CliCommand {
    #[command(about = "Print local ADB, scrcpy, and connected device status")]
    Status(StatusArgs),

    #[command(about = "Kill and restart the local ADB server")]
    ResetAdb,

    #[command(about = "Print shell completions")]
    Completions(CompletionArgs),

    #[command(about = "Launch the Twin menu bar app")]
    App,

    /// iPhones on USB (macOS): `status`, `mirror [--udid UDID]`, `devices
    /// --serial SERIAL` (that Android phone beside the iPhone), `pane`, `ui
    /// [--json]` (what is on its screen, for agents)
    #[command(
        about = "Mirror iPhones on USB (macOS): status, mirror, devices, pane, ui",
        disable_help_flag = true
    )]
    Iphone {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },

    /// Saves a PNG of the open Twin Mirror window's phones to
    /// ~/Downloads/qa/<day>/ and prints its path
    #[command(about = "Screenshot the phones in the open Twin Mirror window")]
    Shot {
        #[arg(
            value_enum,
            help = "Which devices: both (default), android (or pixel), watch, iphone"
        )]
        target: Option<capture::Target>,
    },

    /// Records the open Twin Mirror window's phones to an MP4 in
    /// ~/Downloads/qa/<day>/; stop prints its path
    #[command(about = "Record the phones in the open Twin Mirror window: start, stop")]
    Record {
        #[arg(value_enum)]
        action: capture::RecordAction,
        #[arg(
            value_enum,
            help = "Which devices: both (default), android (or pixel), watch, iphone"
        )]
        target: Option<capture::Target>,
    },

    /// Inspect the live UI hierarchy for Android, Wear OS, or iPhone
    #[command(about = "Inspect the live UI tree (Android, Wear OS, iPhone)")]
    Ui {
        /// Device to inspect: android (or pixel), watch, iphone, or serial/title
        device: Option<String>,
        /// Output structured JSON (matching Android CLI layout format)
        #[arg(long)]
        json: bool,
        /// Return only elements that changed since the last `twin ui` call
        #[arg(long)]
        diff: bool,
        /// Include empty non-interactive layout containers (Android)
        #[arg(long)]
        all: bool,
    },

    /// Tap a mirrored device at normalized (0..1) or pixel coordinates
    #[command(about = "Tap a mirrored device (Android, Wear OS, or iPhone)")]
    Tap {
        /// Device: android (or pixel), watch, iphone, or auto
        device: String,
        /// X coordinate (0..1 normalized or pixels > 1)
        x: f64,
        /// Y coordinate (0..1 normalized or pixels > 1)
        y: f64,
        /// Press duration in milliseconds (for long-press / hold)
        #[arg(long)]
        hold: Option<u64>,
    },

    /// Swipe on a mirrored device between normalized (0..1) or pixel coordinates
    #[command(about = "Swipe on a mirrored device (Android, Wear OS, or iPhone)")]
    Swipe {
        /// Device: android (or pixel), watch, iphone, or auto
        device: String,
        x1: f64,
        y1: f64,
        x2: f64,
        y2: f64,
        /// Swipe duration in milliseconds (default 320)
        #[arg(long)]
        ms: Option<u64>,
    },

    /// Type text into a mirrored device
    #[command(about = "Type text into a mirrored device")]
    Type {
        /// Device: android (or pixel), watch, iphone, or auto
        device: String,
        /// Text to type
        text: String,
    },

    /// Send a navigation or control key (enter, backspace, delete, tab, escape, up, down, left, right)
    #[command(about = "Send a key to a mirrored device")]
    Key {
        /// Device: android (or pixel), watch, iphone, or auto
        device: String,
        /// Key name: enter, backspace, delete, tab, escape, up, down, left, right
        key: String,
    },

    /// Press a hardware button (home, back, lock) on a mirrored device
    #[command(about = "Press a device button (home, back, lock)")]
    Button {
        /// Device: android (or pixel), watch, iphone, or auto
        device: String,
        /// Button: home, back, lock
        button: String,
    },

    /// Manage QA session folders under ~/.local/state/twin/sessions/
    #[command(about = "Start, stop, inspect, or list QA sessions with screens and device logs")]
    Session {
        #[command(subcommand)]
        command: agent::SessionCommand,
    },

    /// Show chronological human and agent actions plus screen changes
    #[command(about = "Show chronological human vs agent actions and screen changes")]
    Trace {
        /// Time window (e.g. 60s, 2m, 1h)
        #[arg(long)]
        since: Option<String>,
        /// Filter by actor: all, human, agent
        #[arg(long, value_enum, default_value_t = agent::ActorFilter::All)]
        actor: agent::ActorFilter,
        /// Filter by device (android, watch, iphone)
        #[arg(long)]
        device: Option<String>,
        /// Explicit session id (defaults to active session or rolling live)
        #[arg(long)]
        session: Option<String>,
        /// Maximum number of events to print
        #[arg(long, default_value_t = 100)]
        limit: usize,
        #[arg(long)]
        json: bool,
    },

    /// Read session device logs (or live logcat fallback)
    #[command(about = "Read mirrored device logs from the active QA session")]
    Logs {
        /// Device: android, watch, iphone
        device: Option<String>,
        /// Number of lines from the end
        #[arg(long, default_value_t = 80)]
        tail: usize,
        /// Case-insensitive filter (supports `|` alternation, e.g. `error|payment`)
        #[arg(long = "match", alias = "pattern")]
        pattern: Option<String>,
        /// Explicit session id
        #[arg(long)]
        session: Option<String>,
    },

    /// Block until a screen settles, a log matches, or an action happens
    #[command(about = "Wait reactively for a screen change, log match, or action")]
    Wait {
        /// Device: both (default), android, watch, iphone
        #[arg(long)]
        device: Option<String>,
        /// What to wait for: any (default), screen, log, action
        #[arg(long = "for", value_enum, default_value_t = agent::WaitFor::Any)]
        wait_for: agent::WaitFor,
        /// Log filter pattern (supports `|` alternation)
        #[arg(long = "match", alias = "pattern")]
        pattern: Option<String>,
        /// Seconds to wait before returning timeout
        #[arg(long, default_value_t = 60)]
        timeout: u64,
        /// Explicit session id
        #[arg(long)]
        session: Option<String>,
        #[arg(long)]
        json: bool,
    },

    /// Print or follow structured NDJSON events (actions + screen changes)
    #[command(about = "Print or follow live NDJSON device events")]
    Events {
        /// Filter by device (android, watch, iphone)
        #[arg(long)]
        device: Option<String>,
        /// Only events within this recent window (e.g. 60s, 5m)
        #[arg(long)]
        since: Option<String>,
        /// Keep streaming new events as they arrive
        #[arg(long)]
        follow: bool,
        /// Explicit session id
        #[arg(long)]
        session: Option<String>,
    },
}

#[derive(Debug, Clone, clap::Args)]
struct StatusArgs {
    #[arg(long, help = "Print status as JSON for desktop UI and automation")]
    json: bool,
}

#[derive(Debug, Clone, clap::Args)]
struct CompletionArgs {
    #[arg(value_enum, default_value_t = CompletionShell::Zsh)]
    shell: CompletionShell,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, ValueEnum)]
enum CompletionShell {
    Zsh,
}

#[derive(Debug, Clone)]
struct ConnectedPhone {
    serial: String,
    display_name: String,
}

enum StartupDeviceChoice {
    Connected(ConnectedPhone),
    PairNew,
    Close,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ScrcpyLaunchMode {
    Menu,
    Background,
    Foreground,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ConnectedAction {
    StartBackground,
    StartForeground,
    Close,
}

impl ConnectedAction {
    fn starts_scrcpy(self) -> bool {
        matches!(self, Self::StartBackground | Self::StartForeground)
    }
}

#[derive(Debug, Serialize)]
struct StatusSnapshot {
    twin_version: &'static str,
    adb: AdbStatus,
    scrcpy: ToolStatus,
    devices: Vec<DeviceStatus>,
    /// iPhones on USB, through Twin.app's dmb; empty without it
    iphones: Vec<Iphone>,
}

#[derive(Debug, Serialize)]
struct AdbStatus {
    path: Option<String>,
    available: bool,
    version: Option<String>,
    mdns_available: Option<bool>,
    error: Option<String>,
    mdns_error: Option<String>,
    devices_error: Option<String>,
}

#[derive(Debug, Serialize)]
struct ToolStatus {
    path: Option<String>,
    available: bool,
    version: Option<String>,
    warnings: Vec<String>,
    error: Option<String>,
}

#[derive(Debug, Serialize)]
struct DeviceStatus {
    serial: String,
    state: String,
    display_name: String,
    product: Option<String>,
    model: Option<String>,
    device: Option<String>,
    transport_id: Option<String>,
}

impl Args {
    fn scrcpy_launch_mode(&self) -> ScrcpyLaunchMode {
        if self.background {
            ScrcpyLaunchMode::Background
        } else if self.foreground {
            ScrcpyLaunchMode::Foreground
        } else if self.stable {
            ScrcpyLaunchMode::Background
        } else {
            ScrcpyLaunchMode::Menu
        }
    }

    fn scrcpy_options(&self) -> ScrcpyOptions {
        ScrcpyOptions {
            borderless: !self.plain_window,
            always_on_top: self.always_on_top,
            window_title: self.window_title.clone(),
            window_width: self.window_width,
            window_height: self.window_height,
            ..ScrcpyOptions::default()
        }
    }

    fn watch_enabled(&self) -> bool {
        self.watch || self.stable
    }

    fn keep_screen_awake_enabled(&self) -> bool {
        self.keep_screen_awake || self.stable
    }

    fn wifi_doctor_enabled(&self) -> bool {
        self.wifi_doctor || self.stable
    }

    fn keepalive_interval(&self) -> Duration {
        Duration::from_secs(self.keepalive_interval.max(1))
    }

    fn keepalive_failures(&self) -> u8 {
        self.keepalive_failures.max(1)
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) if ui::is_cancelled(&error) => ExitCode::SUCCESS,
        Err(error) => {
            ui::error(format!("{error:#}"));
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<()> {
    let args = Args::parse();

    if let Some(command) = args.command.as_ref() {
        return handle_cli_command(command, &args);
    }

    let timeout = Duration::from_secs(args.timeout);

    ui::title("twin", "Twin");
    ui::status("Checking ADB...");
    let adb = Adb::resolve(args.adb.clone())?;

    if args.reset_adb {
        reset_adb_server(&adb)?;
        adb.version()
            .context("ADB still did not answer after restarting the server")?;
    } else {
        ensure_adb_ready(&adb)?;
    }

    ensure_adb_mdns_ready(&adb)?;

    let phone = if let Some(serial) = args.device_serial.as_deref() {
        connected_phone_for_serial(&adb, serial)?
    } else if args.connect_only {
        match connect_only_phone(&adb, timeout)? {
            Some(phone) => phone,
            None => return Ok(()),
        }
    } else {
        match startup_device_choice(&adb)? {
            StartupDeviceChoice::Connected(phone) => phone,
            StartupDeviceChoice::PairNew => retrying_pairing_flow(&adb, timeout)?,
            StartupDeviceChoice::Close => return Ok(()),
        }
    };

    ui::success(format!("Connected to {}", phone.display_name));
    let action = connected_phone_action(&args)?;
    prepare_connected_phone(&adb, &phone, &args, action);
    handle_connected_phone(&adb, &phone, &args, action)
}

fn ensure_adb_ready(adb: &Adb) -> Result<()> {
    match adb.version() {
        Ok(_) => Ok(()),
        Err(error) => {
            ui::warn(format!("ADB did not answer cleanly: {error:#}"));
            reset_adb_server(adb)?;
            adb.version()
                .context("ADB still did not answer after restarting the server")?;
            Ok(())
        }
    }
}

fn ensure_adb_mdns_ready(adb: &Adb) -> Result<()> {
    ui::status("Checking ADB mDNS...");
    match check_adb_mdns(adb) {
        Ok(()) => Ok(()),
        Err(error) if adb::error_is_timeout(&error) => {
            ui::warn(format!(
                "ADB mDNS check timed out: {error:#}. Restarting ADB server once..."
            ));
            reset_adb_server(adb)?;

            match check_adb_mdns(adb) {
                Ok(()) => Ok(()),
                Err(error) if adb::error_is_timeout(&error) => {
                    ui::warn(format!(
                        "ADB mDNS still timed out after restart: {error:#}. Continuing with manual and Bonjour fallbacks."
                    ));
                    Ok(())
                }
                Err(error) => {
                    ui::warn(format!(
                        "could not run adb mdns check after restart: {error:#}"
                    ));
                    Ok(())
                }
            }
        }
        Err(error) => {
            ui::warn(format!("could not run adb mdns check: {error:#}"));
            Ok(())
        }
    }
}

fn check_adb_mdns(adb: &Adb) -> Result<()> {
    match adb.mdns_check() {
        Ok(output) if output.status.success() => Ok(()),
        Ok(output) => {
            ui::warn(format!(
                "adb mdns check reported a problem: {}",
                output.combined_output()
            ));
            Ok(())
        }
        Err(error) => Err(error),
    }
}

fn handle_cli_command(command: &CliCommand, args: &Args) -> Result<()> {
    match command {
        CliCommand::Status(status_args) => print_status(args, status_args),
        CliCommand::ResetAdb => {
            let adb = Adb::resolve(args.adb.clone())?;
            reset_adb_server(&adb)
        }
        CliCommand::Completions(args) => print_completions(args),
        CliCommand::App => launch_app(),
        CliCommand::Shot { target } => capture::shot(*target),
        CliCommand::Record { action, target } => capture::record(*action, *target),
        CliCommand::Ui {
            device,
            json,
            diff,
            all,
        } => ui_tree::run(device.as_deref(), *json, *diff, *all, args.adb.clone()),
        CliCommand::Tap { device, x, y, hold } => {
            agent::tap(device, *x, *y, *hold, args.adb.clone())
        }
        CliCommand::Swipe {
            device,
            x1,
            y1,
            x2,
            y2,
            ms,
        } => agent::swipe(device, *x1, *y1, *x2, *y2, *ms, args.adb.clone()),
        CliCommand::Type { device, text } => agent::type_text(device, text),
        CliCommand::Key { device, key } => agent::key(device, key),
        CliCommand::Button { device, button } => agent::button(device, button),
        CliCommand::Session { command } => agent::handle_session(command, args.adb.clone()),
        CliCommand::Trace {
            since,
            actor,
            device,
            session,
            limit,
            json,
        } => agent::trace(
            since.as_deref(),
            *actor,
            device.as_deref(),
            session.as_deref(),
            *limit,
            *json,
        ),
        CliCommand::Logs {
            device,
            tail,
            pattern,
            session,
        } => agent::logs(
            device.as_deref(),
            *tail,
            pattern.as_deref(),
            session.as_deref(),
            args.adb.clone(),
        ),
        CliCommand::Wait {
            device,
            wait_for,
            pattern,
            timeout,
            session,
            json,
        } => agent::wait_for_event(
            device.as_deref(),
            *wait_for,
            pattern.as_deref(),
            *timeout,
            session.as_deref(),
            *json,
        ),
        CliCommand::Events {
            device,
            since,
            follow,
            session,
        } => agent::events(
            device.as_deref(),
            since.as_deref(),
            *follow,
            session.as_deref(),
        ),
        CliCommand::Iphone { args: dmb_args } => {
            let dmb = Dmb::resolve().context("iPhone mirroring needs Twin.app on macOS")?;
            let status = dmb.run(dmb_args, args.adb.clone())?;
            if !status.success() {
                std::process::exit(status.code().unwrap_or(1));
            }
            Ok(())
        }
    }
}

fn launch_app() -> Result<()> {
    if let Some(app_bundle) = installed_bundles()
        .into_iter()
        .find(|bundle| bundle.is_dir())
    {
        // Without -n, so a running Twin is not started a second time
        let status = ProcessCommand::new("open")
            .arg(&app_bundle)
            .status()
            .with_context(|| format!("could not launch {}", app_bundle.display()))?;

        if status.success() {
            ui::success(format!("Launched {}.", app_bundle.display()));
            return Ok(());
        }

        bail!("open exited with status {status}");
    }

    let app_path = env::current_exe()
        .ok()
        .and_then(|exe| Some(exe.parent()?.join(APP_BINARY_NAME)))
        .filter(|path| path.is_file())
        .unwrap_or_else(|| PathBuf::from(APP_BINARY_NAME));

    let child = ProcessCommand::new(&app_path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .with_context(|| {
            format!(
                "could not launch {}. Install it next to twin or put it on PATH",
                app_path.display()
            )
        })?;

    ui::success(format!(
        "Launched the Twin menu bar app (pid {}).",
        child.id()
    ));
    Ok(())
}

fn print_status(args: &Args, status_args: &StatusArgs) -> Result<()> {
    let snapshot = collect_status(args);

    if status_args.json {
        println!("{}", serde_json::to_string_pretty(&snapshot)?);
        return Ok(());
    }

    ui::title("twin", "Local status");
    print_tool_status(
        "ADB",
        &snapshot.adb.path,
        snapshot.adb.available,
        &snapshot.adb.version,
        &[],
        &snapshot.adb.error,
    );

    if let Some(mdns_available) = snapshot.adb.mdns_available {
        if mdns_available {
            ui::success("ADB mDNS is available.");
        } else if let Some(error) = &snapshot.adb.mdns_error {
            ui::warn(format!("ADB mDNS is unavailable: {error}"));
        }
    }

    print_tool_status(
        "scrcpy",
        &snapshot.scrcpy.path,
        snapshot.scrcpy.available,
        &snapshot.scrcpy.version,
        &snapshot.scrcpy.warnings,
        &snapshot.scrcpy.error,
    );

    match snapshot.devices.as_slice() {
        [] if snapshot.adb.devices_error.is_none() => ui::status("No connected ADB devices."),
        [] => {}
        devices => {
            ui::status("Connected ADB devices:");
            for device in devices {
                println!("  {} ({})", device.display_name, device.state);
            }
        }
    }

    if let Some(error) = &snapshot.adb.devices_error {
        ui::warn(format!("could not list devices: {error}"));
    }

    if !snapshot.iphones.is_empty() {
        ui::status("iPhones on USB:");
        for iphone in &snapshot.iphones {
            println!("  {} ({})", iphone.name, iphone.model);
        }
    }

    Ok(())
}

fn print_tool_status(
    name: &str,
    path: &Option<String>,
    available: bool,
    version: &Option<String>,
    warnings: &[String],
    error: &Option<String>,
) {
    match (available, path, version, error) {
        (true, Some(path), Some(version), _) => ui::success(format!("{name}: {path} ({version})")),
        (true, Some(path), None, _) => ui::success(format!("{name}: {path}")),
        (true, None, _, _) => ui::success(format!("{name}: available")),
        (false, _, _, Some(error)) => ui::warn(format!("{name}: {error}")),
        (false, _, _, None) => ui::warn(format!("{name}: unavailable")),
    }

    for warning in warnings {
        ui::warn(warning);
    }
}

fn collect_status(args: &Args) -> StatusSnapshot {
    let mut adb_status = AdbStatus {
        path: None,
        available: false,
        version: None,
        mdns_available: None,
        error: None,
        mdns_error: None,
        devices_error: None,
    };
    let mut devices = Vec::new();
    let mut scrcpy_adb = None;

    match Adb::resolve(args.adb.clone()) {
        Ok(adb) => {
            scrcpy_adb = Some(adb.clone());
            adb_status.path = Some(adb.path().display().to_string());

            match adb.version() {
                Ok(output) => {
                    adb_status.available = true;
                    adb_status.version = first_non_empty_line(&output.combined_output());
                }
                Err(error) => adb_status.error = Some(format!("{error:#}")),
            }

            if adb_status.available {
                let (mdns_available, mdns_error) = collect_adb_mdns_status(&adb);
                adb_status.mdns_available = mdns_available;
                adb_status.mdns_error = mdns_error;

                match adb.devices() {
                    Ok(adb_devices) => {
                        devices = adb_devices.into_iter().map(DeviceStatus::from).collect();
                    }
                    Err(error) => adb_status.devices_error = Some(format!("{error:#}")),
                }
            }
        }
        Err(error) => adb_status.error = Some(format!("{error:#}")),
    }

    StatusSnapshot {
        twin_version: env!("CARGO_PKG_VERSION"),
        adb: adb_status,
        scrcpy: collect_scrcpy_status(args, scrcpy_adb),
        devices,
        iphones: Dmb::resolve()
            .and_then(|dmb| dmb.iphones())
            .unwrap_or_default(),
    }
}

fn collect_adb_mdns_status(adb: &Adb) -> (Option<bool>, Option<String>) {
    match adb.mdns_check() {
        Ok(output) if output.status.success() => (Some(true), None),
        Ok(output) => (
            Some(false),
            Some(fallback_status_message(&output.combined_output())),
        ),
        Err(error) => (Some(false), Some(format!("{error:#}"))),
    }
}

fn collect_scrcpy_status(args: &Args, adb: Option<Adb>) -> ToolStatus {
    match Scrcpy::resolve_with_adb(args.scrcpy.clone(), args.no_scrcpy_check, adb) {
        Ok(scrcpy) => {
            let diagnostics = scrcpy_diagnostics(args, &scrcpy);
            ToolStatus {
                path: Some(scrcpy.path().display().to_string()),
                available: true,
                version: diagnostics.version_line,
                warnings: diagnostics.warnings,
                error: None,
            }
        }
        Err(error) => ToolStatus {
            path: None,
            available: false,
            version: None,
            warnings: Vec::new(),
            error: Some(format!("{error:#}")),
        },
    }
}

fn first_non_empty_line(value: &str) -> Option<String> {
    value
        .lines()
        .map(str::trim)
        .find(|line| !line.is_empty())
        .map(ToString::to_string)
}

fn fallback_status_message(output: &str) -> String {
    let output = output.trim();

    if output.is_empty() {
        "command exited without output".to_string()
    } else {
        output.to_string()
    }
}

impl From<adb::AdbDevice> for DeviceStatus {
    fn from(device: adb::AdbDevice) -> Self {
        let state = match &device.state {
            adb::DeviceState::Device => "device",
            adb::DeviceState::Offline => "offline",
            adb::DeviceState::Unauthorized => "unauthorized",
            adb::DeviceState::Other(value) => value,
        }
        .to_string();

        Self {
            serial: device.serial.clone(),
            state,
            display_name: device.display_name(),
            product: device.product,
            model: device.model,
            device: device.device,
            transport_id: device.transport_id,
        }
    }
}

fn print_completions(args: &CompletionArgs) -> Result<()> {
    let mut command = Args::command().bin_name(BINARY_NAME);
    let mut stdout = io::stdout();

    match args.shell {
        CompletionShell::Zsh => {
            clap_complete::generate(Shell::Zsh, &mut command, BINARY_NAME, &mut stdout);
        }
    }

    Ok(())
}

fn prepare_connected_phone(
    adb: &Adb,
    phone: &ConnectedPhone,
    args: &Args,
    action: ConnectedAction,
) {
    if should_request_stay_awake(args, action) {
        match adb.stay_awake(&phone.serial) {
            Ok(()) => ui::success("Requested Android stay-awake mode."),
            Err(error) => ui::warn(format!(
                "could not enable Android stay-awake mode: {error:#}"
            )),
        }
    }

    if args.wifi_doctor_enabled() {
        let mut last_wifi_status = None;
        report_wifi_status(adb, &phone.serial, &mut last_wifi_status);
    }
}

fn handle_connected_phone(
    adb: &Adb,
    phone: &ConnectedPhone,
    args: &Args,
    action: ConnectedAction,
) -> Result<()> {
    if let Some(scrcpy_mode) = watch_plan(args, action) {
        return watch_connected_phone(adb, phone, args, scrcpy_mode);
    }

    match action {
        ConnectedAction::StartBackground => start_scrcpy_background(adb, phone, args),
        ConnectedAction::StartForeground => start_scrcpy_foreground(adb, phone, args),
        ConnectedAction::Close => Ok(()),
    }
}

/// With `--watch` (or `--stable`), what watch mode runs beside the
/// keepalives: scrcpy in this mode, or nothing for `--connect-only`; `None`
/// when Twin does not watch (no `--watch`, or Close picked in the menu)
fn watch_plan(args: &Args, action: ConnectedAction) -> Option<Option<ScrcpyRunMode>> {
    if !args.watch_enabled() {
        return None;
    }

    match action {
        ConnectedAction::StartBackground => Some(Some(ScrcpyRunMode::Background)),
        ConnectedAction::StartForeground => Some(Some(ScrcpyRunMode::Foreground)),
        ConnectedAction::Close if args.connect_only => Some(None),
        ConnectedAction::Close => None,
    }
}

fn should_request_stay_awake(args: &Args, action: ConnectedAction) -> bool {
    args.keep_screen_awake_enabled() || action.starts_scrcpy()
}

fn connected_phone_action(args: &Args) -> Result<ConnectedAction> {
    if args.connect_only {
        return Ok(ConnectedAction::Close);
    }

    match args.scrcpy_launch_mode() {
        ScrcpyLaunchMode::Background => return Ok(ConnectedAction::StartBackground),
        ScrcpyLaunchMode::Foreground => return Ok(ConnectedAction::StartForeground),
        ScrcpyLaunchMode::Menu => {}
    }

    let background_label = if args.watch_enabled() {
        "Start scrcpy and keep watching ADB"
    } else {
        "Start scrcpy and close Twin"
    };

    match ui::menu_with_default(
        &[background_label, "Start scrcpy and wait", "Close"],
        1,
        Duration::from_secs(5),
    )? {
        1 => Ok(ConnectedAction::StartBackground),
        2 => Ok(ConnectedAction::StartForeground),
        3 => Ok(ConnectedAction::Close),
        _ => unreachable!("ui::menu only returns a valid option"),
    }
}

fn connect_only_phone(adb: &Adb, timeout: Duration) -> Result<Option<ConnectedPhone>> {
    ui::status("Checking for already-connected phones...");
    let ready_phones = wait_for_startup_connected_phones(adb, Duration::from_secs(2))?;

    match ready_phones.len() {
        0 => retrying_pairing_flow(adb, timeout).map(Some),
        1 => {
            let phone = ready_phones[0].clone();
            ui::success(format!(
                "ADB is already connected to {}.",
                phone.display_name
            ));
            Ok(Some(phone))
        }
        count => {
            ui::success(format!("ADB is already connected to {count} devices."));
            Ok(None)
        }
    }
}

fn start_scrcpy_background(adb: &Adb, phone: &ConnectedPhone, args: &Args) -> Result<()> {
    let scrcpy = resolve_scrcpy(args, adb)?;
    let pid = scrcpy.launch_background(&phone.serial, &args.scrcpy_options())?;
    ui::success(format!("Started scrcpy (pid {pid}); Twin can close now."));
    Ok(())
}

fn start_scrcpy_foreground(adb: &Adb, phone: &ConnectedPhone, args: &Args) -> Result<()> {
    let scrcpy = resolve_scrcpy(args, adb)?;
    scrcpy.launch(&phone.serial, &args.scrcpy_options())
}

fn watch_connected_phone(
    adb: &Adb,
    phone: &ConnectedPhone,
    args: &Args,
    scrcpy_mode: Option<ScrcpyRunMode>,
) -> Result<()> {
    // scrcpy in the foreground owns the terminal: no raw-mode key reads
    // while it runs, so ⌃ + C (which stops both) is the way out
    let stop_hint = if scrcpy_mode == Some(ScrcpyRunMode::Foreground) {
        "Press ⌃ + C to stop watching, or close the scrcpy window."
    } else {
        "Press either ⌃ + C, ESC, C or X to stop watching."
    };
    ui::section(
        "Watch mode",
        [
            "Sending ADB keepalives to detect stale wireless transports.",
            "When the device drops, Twin tries adb reconnect and mDNS endpoints.",
            stop_hint,
        ],
    );

    let scrcpy = if scrcpy_mode.is_some() {
        Some(resolve_scrcpy(args, adb)?)
    } else {
        None
    };
    let scrcpy_options = args.scrcpy_options();
    let mut serial = phone.serial.clone();
    // Killed on every way out of watch mode, cancel and errors too
    let mut child = SupervisedChild::default();
    if let (Some(scrcpy), Some(mode)) = (&scrcpy, scrcpy_mode) {
        child.start(spawn_supervised_scrcpy(
            scrcpy,
            &serial,
            &scrcpy_options,
            mode,
        )?);
    }
    let mut failed_keepalives = 0;
    let mut last_wifi_status = None;

    loop {
        if let Some(status) = child.exited().context("failed to check scrcpy status")? {
            if status.success() {
                ui::success("scrcpy closed; stopped watching.");
                return Ok(());
            }

            ui::warn(format!(
                "scrcpy exited with status {status}; it will restart when ADB is ready."
            ));
        }

        match adb.keepalive(&serial) {
            Ok(()) => {
                if failed_keepalives > 0 {
                    ui::success("ADB keepalive recovered.");
                }

                failed_keepalives = 0;

                if args.wifi_doctor_enabled() {
                    report_wifi_status(adb, &serial, &mut last_wifi_status);
                }

                if !child.is_running()
                    && let (Some(scrcpy), Some(mode)) = (&scrcpy, scrcpy_mode)
                {
                    child.start(spawn_supervised_scrcpy(
                        scrcpy,
                        &serial,
                        &scrcpy_options,
                        mode,
                    )?);
                }
            }
            Err(error) => {
                failed_keepalives += 1;
                ui::warn(format!(
                    "ADB keepalive failed ({failed_keepalives}/{}): {error:#}",
                    args.keepalive_failures()
                ));

                if failed_keepalives >= args.keepalive_failures() {
                    match reconnect_watched_phone(adb, &serial) {
                        Ok(reconnected) => {
                            if reconnected.serial != serial {
                                // scrcpy still mirrors the dropped serial
                                child.stop();
                            }
                            serial = reconnected.serial;
                            failed_keepalives = 0;
                            last_wifi_status = None;
                            ui::success(format!(
                                "Watch mode reconnected to {}",
                                reconnected.display_name
                            ));
                        }
                        Err(reconnect_error) => {
                            ui::warn(format!("automatic reconnect failed: {reconnect_error:#}"));
                        }
                    }
                }
            }
        }

        if scrcpy_mode == Some(ScrcpyRunMode::Foreground) && child.is_running() {
            thread::sleep(args.keepalive_interval());
        } else {
            ui::sleep_or_cancel(args.keepalive_interval())?;
        }
    }
}

/// The scrcpy watch mode supervises, killed and reaped when replaced,
/// stopped or dropped
#[derive(Default)]
struct SupervisedChild(Option<Child>);

impl SupervisedChild {
    fn start(&mut self, child: Child) {
        self.stop();
        self.0 = Some(child);
    }

    fn is_running(&self) -> bool {
        self.0.is_some()
    }

    /// The exit status once the child has ended; it is then no longer held
    fn exited(&mut self) -> io::Result<Option<std::process::ExitStatus>> {
        let Some(child) = self.0.as_mut() else {
            return Ok(None);
        };
        let status = child.try_wait()?;
        if status.is_some() {
            self.0 = None;
        }
        Ok(status)
    }

    fn stop(&mut self) {
        if let Some(mut child) = self.0.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

impl Drop for SupervisedChild {
    fn drop(&mut self) {
        self.stop();
    }
}

fn spawn_supervised_scrcpy(
    scrcpy: &Scrcpy,
    serial: &str,
    options: &ScrcpyOptions,
    mode: ScrcpyRunMode,
) -> Result<Child> {
    let child = scrcpy.spawn(serial, options, mode)?;
    ui::success(format!("Started supervised scrcpy (pid {}).", child.id()));
    Ok(child)
}

fn reconnect_watched_phone(adb: &Adb, current_serial: &str) -> Result<ConnectedPhone> {
    ui::status("Trying to reconnect wireless ADB...");
    let baseline_devices = adb::ready_device_serials(&adb.devices().unwrap_or_default());
    let _ = adb.reconnect_offline();

    if let Some(phone) = ready_phone_matching(adb, current_serial, &baseline_devices)? {
        return Ok(phone);
    }

    let timeout = Duration::from_secs(10);

    if is_plausible_endpoint(current_serial)
        && let Ok(device) = connect_to_endpoint(adb, current_serial, &baseline_devices, timeout)
    {
        return Ok(ConnectedPhone {
            serial: device.serial.clone(),
            display_name: device.display_name(),
        });
    }

    for endpoint in reconnect_endpoints(adb, current_serial) {
        match connect_to_endpoint(adb, &endpoint, &baseline_devices, timeout) {
            Ok(device) => {
                return Ok(ConnectedPhone {
                    serial: device.serial.clone(),
                    display_name: device.display_name(),
                });
            }
            Err(error) => ui::warn(format!("reconnect endpoint {endpoint} failed: {error:#}")),
        }
    }

    bail!("no reconnectable wireless debugging endpoint was found")
}

fn ready_phone_matching(
    adb: &Adb,
    expected_serial: &str,
    _baseline_devices: &HashSet<String>,
) -> Result<Option<ConnectedPhone>> {
    let devices = adb.devices()?;
    let services = adb.mdns_services().unwrap_or_default();

    Ok(
        strict_ready_device_for_tracked_serial(&devices, expected_serial, &services).map(
            |device| ConnectedPhone {
                serial: device.serial.clone(),
                display_name: device.display_name(),
            },
        ),
    )
}

fn strict_ready_device_for_tracked_serial(
    devices: &[adb::AdbDevice],
    expected_serial: &str,
    services: &[adb::MdnsService],
) -> Option<adb::AdbDevice> {
    let expected_host = adb::endpoint_host(expected_serial);

    if let Some(device) = devices
        .iter()
        .filter(|device| device.state == adb::DeviceState::Device)
        .find(|device| {
            device.serial == expected_serial || adb::endpoint_host(&device.serial) == expected_host
        })
        .cloned()
    {
        return Some(device);
    }

    services
        .iter()
        .filter(|service| {
            service.is_connect_service()
                && (adb::serial_matches_connect_service(expected_serial, service)
                    || adb::endpoint_host(&service.address) == expected_host)
        })
        .find_map(|service| {
            adb::matching_ready_device_for_connect_service(devices, service, &HashSet::new())
        })
}

fn connected_phone_for_serial(adb: &Adb, serial: &str) -> Result<ConnectedPhone> {
    // Require the exact serial, not the fuzzy `matching_ready_device` fallback,
    // which would otherwise select an unrelated sole ready device.
    adb.devices()?
        .into_iter()
        .find(|device| device.serial == serial && device.state == adb::DeviceState::Device)
        .map(|device| ConnectedPhone {
            display_name: device.display_name(),
            serial: device.serial,
        })
        .with_context(|| {
            format!("ADB device {serial} is not connected or is not in the ready device state")
        })
}

fn reconnect_endpoints(adb: &Adb, current_serial: &str) -> Vec<String> {
    let services = adb.mdns_services().unwrap_or_default();
    reconnect_endpoints_from_services(current_serial, &services)
}

fn reconnect_endpoints_from_services(
    current_serial: &str,
    services: &[adb::MdnsService],
) -> Vec<String> {
    let host = adb::endpoint_host(current_serial);
    let connect_services: Vec<_> = services
        .iter()
        .filter(|service| service.is_connect_service())
        .collect();

    let matching_mdns_serial: Vec<String> = connect_services
        .iter()
        .filter(|service| adb::serial_matches_connect_service(current_serial, service))
        .map(|service| service.address.clone())
        .collect();

    if !matching_mdns_serial.is_empty() {
        return matching_mdns_serial;
    }

    if adb::is_mdns_wireless_serial(current_serial) {
        return Vec::new();
    }

    let connect_endpoints: Vec<String> = connect_services
        .iter()
        .map(|service| service.address.clone())
        .collect();

    let same_host: Vec<String> = connect_endpoints
        .iter()
        .filter(|endpoint| adb::endpoint_host(endpoint) == host)
        .cloned()
        .collect();

    same_host
}

fn report_wifi_status(adb: &Adb, serial: &str, last_status: &mut Option<String>) {
    match adb.wifi_status(serial) {
        Ok(status) if last_status.as_deref() != Some(status.as_str()) => {
            ui::status(format!("Wi-Fi: {status}"));
            *last_status = Some(status);
        }
        Ok(_) => {}
        Err(error) => ui::warn(format!("could not read Wi-Fi status: {error:#}")),
    }
}

fn resolve_scrcpy(args: &Args, adb: &Adb) -> Result<Scrcpy> {
    let scrcpy =
        Scrcpy::resolve_with_adb(args.scrcpy.clone(), args.no_scrcpy_check, Some(adb.clone()))
            .context("scrcpy was not found. Install scrcpy, then try again")?;

    for warning in scrcpy_diagnostics(args, &scrcpy).warnings {
        ui::warn(warning);
    }

    Ok(scrcpy)
}

/// scrcpy's version and option warnings; `--no-scrcpy-check` skips running it
fn scrcpy_diagnostics(args: &Args, scrcpy: &Scrcpy) -> ScrcpyDiagnostics {
    if args.no_scrcpy_check {
        return ScrcpyDiagnostics {
            version_line: None,
            warnings: Vec::new(),
        };
    }

    scrcpy.diagnostics(&args.scrcpy_options())
}

fn startup_device_choice(adb: &Adb) -> Result<StartupDeviceChoice> {
    ui::status("Checking for already-connected phones...");
    match startup_device_choice_once(adb) {
        Ok(choice) => Ok(choice),
        Err(error) if adb::error_is_timeout(&error) => {
            ui::warn(format!(
                "ADB device listing timed out: {error:#}. Restarting ADB server once..."
            ));
            reset_adb_server(adb)?;
            startup_device_choice_once(adb)
                .context("ADB devices still did not answer after restarting the server")
        }
        Err(error) => Err(error),
    }
}

fn startup_device_choice_once(adb: &Adb) -> Result<StartupDeviceChoice> {
    let ready_phones = wait_for_startup_connected_phones(adb, Duration::from_secs(2))?;

    match ready_phones.len() {
        0 => Ok(StartupDeviceChoice::PairNew),
        1 => {
            let phone = ready_phones[0].clone();
            ui::success(format!(
                "ADB is already connected to {}.",
                phone.display_name
            ));
            Ok(StartupDeviceChoice::Connected(phone))
        }
        _ => {
            ui::status("ADB is already connected to multiple devices.");

            let mut options: Vec<String> = ready_phones
                .iter()
                .map(|phone| format!("Use {}", phone.display_name))
                .collect();
            options.push("Pair a new phone".to_string());
            options.push("Close".to_string());

            let option_refs: Vec<&str> = options.iter().map(String::as_str).collect();
            let selected = ui::menu(&option_refs)?;

            if selected <= ready_phones.len() {
                return Ok(StartupDeviceChoice::Connected(
                    ready_phones[selected - 1].clone(),
                ));
            }

            if selected == ready_phones.len() + 1 {
                return Ok(StartupDeviceChoice::PairNew);
            }

            Ok(StartupDeviceChoice::Close)
        }
    }
}

fn wait_for_startup_connected_phones(adb: &Adb, timeout: Duration) -> Result<Vec<ConnectedPhone>> {
    let deadline = Instant::now() + timeout;

    loop {
        let ready_phones = ready_connected_phones(adb)?;

        if !ready_phones.is_empty() || Instant::now() >= deadline {
            return Ok(ready_phones);
        }

        thread::sleep(Duration::from_millis(250));
    }
}

fn ready_connected_phones(adb: &Adb) -> Result<Vec<ConnectedPhone>> {
    let mut devices = adb.devices()?;
    let services = if devices
        .iter()
        .any(|device| device.state == adb::DeviceState::Device)
    {
        adb.mdns_services().unwrap_or_default()
    } else {
        Vec::new()
    };

    if disconnect_duplicate_wireless_aliases(adb, &devices, &services) {
        devices = adb.devices().unwrap_or(devices);
    }

    Ok(connected_phones_from_devices(devices, &services))
}

fn connected_phones_from_devices(
    devices: Vec<adb::AdbDevice>,
    services: &[adb::MdnsService],
) -> Vec<ConnectedPhone> {
    adb::dedupe_ready_devices(devices, services)
        .into_iter()
        .filter(|device| device.state == adb::DeviceState::Device)
        .map(|device| ConnectedPhone {
            serial: device.serial.clone(),
            display_name: device.display_name(),
        })
        .collect()
}

fn disconnect_duplicate_wireless_aliases(
    adb: &Adb,
    devices: &[adb::AdbDevice],
    services: &[adb::MdnsService],
) -> bool {
    let aliases = adb::duplicate_wireless_endpoint_aliases(devices, services);

    for alias in &aliases {
        ui::status(format!("Removing duplicate ADB transport {alias}..."));

        match adb.disconnect(alias) {
            Ok(_) => ui::success(format!("Removed duplicate ADB transport {alias}.")),
            Err(error) => ui::warn(format!(
                "could not remove duplicate ADB transport {alias}: {error:#}"
            )),
        }
    }

    !aliases.is_empty()
}

fn reset_adb_server(adb: &Adb) -> Result<()> {
    ui::status("Resetting local ADB server...");
    adb.reset_server()?;
    ui::success("ADB server restarted.");
    Ok(())
}

fn retrying_pairing_flow(adb: &Adb, timeout: Duration) -> Result<ConnectedPhone> {
    // Shared by every retry, so a phone a cancelled attempt connected is
    // still offered
    let mut baseline = pairing_flow::PairingBaseline::default();
    loop {
        match pair_and_connect(adb, timeout, &mut baseline) {
            Ok(phone) => return Ok(phone),
            Err(error) => {
                if ui::is_cancelled(&error) {
                    ui::success("Pairing cancelled.");
                } else {
                    ui::error(format!("{error:#}"));
                }

                match ui::menu(&[
                    "Retry QR pairing",
                    "Enter phone IP:port manually",
                    "Reset ADB server and retry",
                    "Pair with pairing code",
                    "Close",
                ])? {
                    1 => continue,
                    2 => match manual_connect_flow(adb, timeout) {
                        Ok(phone) => return Ok(phone),
                        Err(error) if ui::is_cancelled(&error) => return Err(error),
                        Err(error) => {
                            ui::error(format!("{error:#}"));
                            continue;
                        }
                    },
                    3 => {
                        reset_adb_server(adb)?;
                        continue;
                    }
                    4 => match pairing_code_flow(adb, timeout) {
                        Ok(phone) => return Ok(phone),
                        Err(error) if ui::is_cancelled(&error) => return Err(error),
                        Err(error) => {
                            ui::error(format!("{error:#}"));
                            continue;
                        }
                    },
                    5 => return Err(ui::cancelled()),
                    _ => unreachable!("ui::menu only returns a valid option"),
                }
            }
        }
    }
}

fn manual_connect_flow(adb: &Adb, timeout: Duration) -> Result<ConnectedPhone> {
    let baseline_devices = adb::ready_device_serials(&adb.devices().unwrap_or_default());
    let device = manual_connect_device(adb, &baseline_devices, timeout)?;

    Ok(ConnectedPhone {
        serial: device.serial.clone(),
        display_name: device.display_name(),
    })
}

fn manual_connect_device(
    adb: &Adb,
    baseline_devices: &HashSet<String>,
    timeout: Duration,
) -> Result<adb::AdbDevice> {
    ui::section(
        "Manual connection",
        [
            "On your Android phone, go back to the main Wireless debugging screen.",
            "Copy the value shown as \"IP address & Port\".",
        ],
    );

    let endpoint = prompt_endpoint("Enter phone IP:port")?;
    connect_to_endpoint(adb, &endpoint, baseline_devices, timeout)
}

fn pairing_code_flow(adb: &Adb, timeout: Duration) -> Result<ConnectedPhone> {
    ui::section(
        "Pair with pairing code",
        [
            "On your Android phone, go to Developer options -> Wireless debugging.",
            "Tap \"Pair device with pairing code\".",
            "Enter the pairing IP:port and pairing code shown on the phone.",
        ],
    );

    let pairing_endpoint = prompt_endpoint("Enter pairing IP:port")?;
    let pairing_code = ui::prompt_required("Enter pairing code")?;

    ui::status(format!("Pairing with {pairing_endpoint}..."));
    adb.pair(&pairing_endpoint, &pairing_code)?;

    ui::success("Pairing succeeded.");
    ui::section(
        "Connect paired phone",
        [
            "Close the pairing-code dialog on the phone.",
            "On the main Wireless debugging screen, copy \"IP address & Port\".",
        ],
    );

    let connect_endpoint = prompt_endpoint("Enter phone IP:port")?;
    let baseline_devices = adb::ready_device_serials(&adb.devices().unwrap_or_default());
    let device = connect_to_endpoint(adb, &connect_endpoint, &baseline_devices, timeout)?;

    Ok(ConnectedPhone {
        serial: device.serial.clone(),
        display_name: device.display_name(),
    })
}

fn prompt_endpoint(label: &str) -> Result<String> {
    loop {
        let endpoint = ui::prompt_required(label)?;

        if is_plausible_endpoint(&endpoint) {
            return Ok(endpoint);
        }

        ui::warn("Use the full value shown on the phone, for example 192.168.68.54:37123.");
    }
}

fn is_plausible_endpoint(endpoint: &str) -> bool {
    let endpoint = endpoint.trim();

    if endpoint.is_empty() || endpoint.contains(char::is_whitespace) {
        return false;
    }

    let Some((host, port)) = endpoint.rsplit_once(':') else {
        return false;
    };

    !host.is_empty() && matches!(port.parse::<u16>(), Ok(port) if port > 0)
}

fn connect_to_endpoint(
    adb: &Adb,
    endpoint: &str,
    baseline_devices: &HashSet<String>,
    timeout: Duration,
) -> Result<adb::AdbDevice> {
    ui::status(format!("Connecting to {endpoint}..."));
    let output = adb.connect(endpoint)?;
    let expected_serial = adb::connect_serial_from_output(&output.combined_output())
        .unwrap_or_else(|| endpoint.to_string());

    ui::status("Verifying the device is ready...");
    wait_for_ready_device(adb, &expected_serial, baseline_devices, timeout)
}

fn wait_for_ready_device(
    adb: &Adb,
    expected_serial: &str,
    baseline_devices: &HashSet<String>,
    timeout: Duration,
) -> Result<adb::AdbDevice> {
    let deadline = Instant::now() + timeout;
    ui::status("Waiting for adb devices...");
    ui::status(ui::CANCEL_HINT);
    let mut countdown = ui::Countdown::new("ADB device wait");

    loop {
        countdown.tick(remaining_until(deadline))?;

        let mut devices = adb.devices().unwrap_or_default();
        let services = adb.mdns_services().unwrap_or_default();

        if disconnect_duplicate_wireless_aliases(adb, &devices, &services) {
            devices = adb.devices().unwrap_or(devices);
        }

        if let Some(device) = matching_ready_device_from_snapshot(
            &devices,
            expected_serial,
            baseline_devices,
            &services,
        ) {
            countdown.finish();
            ui::success(format!("ADB device is ready: {}", device.display_name()));
            return Ok(device);
        }

        if Instant::now() >= deadline {
            countdown.finish();
            bail!("timed out waiting for {expected_serial} to appear in adb devices");
        }

        if let Err(error) = ui::sleep_or_cancel(poll_delay(deadline, Duration::from_secs(2))) {
            countdown.finish();
            return Err(error);
        }
    }
}

fn matching_ready_device_from_snapshot(
    devices: &[adb::AdbDevice],
    expected_serial: &str,
    baseline_devices: &HashSet<String>,
    services: &[adb::MdnsService],
) -> Option<adb::AdbDevice> {
    if let Some(device) = adb::matching_ready_device(devices, expected_serial, baseline_devices) {
        return Some(device);
    }

    let expected_host = adb::endpoint_host(expected_serial);

    services
        .iter()
        .filter(|service| {
            service.is_connect_service() && adb::endpoint_host(&service.address) == expected_host
        })
        .find_map(|service| {
            adb::matching_ready_device_for_connect_service(devices, service, baseline_devices)
        })
}

fn pair_and_connect(
    adb: &Adb,
    timeout: Duration,
    baseline: &mut pairing_flow::PairingBaseline,
) -> Result<ConnectedPhone> {
    let mut delegate = CliPairingDelegate::default();
    // Dropping the delegate ends its countdown, on errors too
    let phone = pairing_flow::pair_and_connect_again(adb, timeout, baseline, &mut delegate)?;

    Ok(ConnectedPhone {
        serial: phone.serial,
        display_name: phone.display_name,
    })
}

#[derive(Default)]
struct CliPairingDelegate {
    countdown: Option<(String, ui::Countdown)>,
    offered_multiple_existing_devices: bool,
}

impl CliPairingDelegate {
    fn finish_countdown(&mut self) {
        if let Some((_label, countdown)) = &mut self.countdown {
            countdown.finish();
        }
        self.countdown = None;
    }

    fn tick_countdown(&mut self, label: &str, deadline: Instant) -> Result<()> {
        let recreate = self
            .countdown
            .as_ref()
            .is_none_or(|(current_label, _)| current_label != label);

        if recreate {
            self.finish_countdown();
            self.countdown = Some((label.to_string(), ui::Countdown::new(label)));
        }

        if let Some((_label, countdown)) = &mut self.countdown {
            countdown.tick(remaining_until(deadline))?;
        }

        Ok(())
    }
}

impl Drop for CliPairingDelegate {
    fn drop(&mut self) {
        self.finish_countdown();
    }
}

impl PairingFlowDelegate for CliPairingDelegate {
    fn on_event(&mut self, event: PairingEvent) -> Result<()> {
        match event {
            PairingEvent::Section { title, lines } => {
                self.finish_countdown();
                ui::section(title, lines);
            }
            PairingEvent::QrReady(qr) => {
                self.finish_countdown();
                ui::print_qr(&qr.render_terminal()?);
                ui::blank_line();
                ui::status(ui::CANCEL_HINT);
            }
            PairingEvent::Progress(progress) => {
                if let Some(deadline) = progress.deadline {
                    self.tick_countdown(&progress.title, deadline)?;
                } else {
                    self.finish_countdown();
                    ui::status(progress.title);
                    if !progress.detail.is_empty() {
                        ui::status(progress.detail);
                    }
                }
            }
            PairingEvent::Status(message) => {
                self.finish_countdown();
                ui::status(message);
            }
            PairingEvent::Success(message) => {
                self.finish_countdown();
                ui::success(message);
            }
            PairingEvent::Warning(message) => {
                self.finish_countdown();
                ui::warn(message);
            }
        }

        Ok(())
    }

    fn sleep(&mut self, duration: Duration) -> Result<()> {
        ui::sleep_or_cancel(duration)
    }

    fn choose_already_connected(
        &mut self,
        phones: &[pairing_flow::ConnectedPhone],
    ) -> Result<AlreadyConnectedChoice> {
        match phones.len() {
            0 => Ok(AlreadyConnectedChoice::KeepWaiting),
            1 => Ok(AlreadyConnectedChoice::Use(0)),
            _ if self.offered_multiple_existing_devices => Ok(AlreadyConnectedChoice::KeepWaiting),
            _ => {
                self.finish_countdown();
                ui::status("ADB already sees multiple ready devices.");

                let mut options: Vec<String> = phones
                    .iter()
                    .map(|phone| format!("Use {}", phone.display_name))
                    .collect();
                options.push("Keep waiting for QR scan".to_string());

                let option_refs: Vec<&str> = options.iter().map(String::as_str).collect();
                let selected = ui::menu(&option_refs)?;
                self.offered_multiple_existing_devices = true;

                if selected <= phones.len() {
                    Ok(AlreadyConnectedChoice::Use(selected - 1))
                } else {
                    Ok(AlreadyConnectedChoice::KeepWaiting)
                }
            }
        }
    }

    fn manual_connect_endpoint(&mut self) -> Result<Option<String>> {
        self.finish_countdown();
        ui::section(
            "Manual connection",
            [
                "On your Android phone, go back to the main Wireless debugging screen.",
                "Copy the value shown as \"IP address & Port\".",
            ],
        );
        prompt_endpoint("Enter phone IP:port").map(Some)
    }
}

fn remaining_until(deadline: Instant) -> Duration {
    deadline.saturating_duration_since(Instant::now())
}

fn poll_delay(deadline: Instant, max_delay: Duration) -> Duration {
    remaining_until(deadline).min(max_delay)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_scrcpy_launch_flags() {
        let default_args = Args::try_parse_from(["twin"]).unwrap();
        assert_eq!(default_args.scrcpy_launch_mode(), ScrcpyLaunchMode::Menu);

        let background_args = Args::try_parse_from(["twin", "--background"]).unwrap();
        assert_eq!(
            background_args.scrcpy_launch_mode(),
            ScrcpyLaunchMode::Background
        );

        let foreground_args = Args::try_parse_from(["twin", "--foreground"]).unwrap();
        assert_eq!(
            foreground_args.scrcpy_launch_mode(),
            ScrcpyLaunchMode::Foreground
        );
    }

    #[test]
    fn stable_mode_enables_supervision_defaults() {
        let args = Args::try_parse_from(["twin", "--stable"]).unwrap();

        assert_eq!(args.scrcpy_launch_mode(), ScrcpyLaunchMode::Background);
        assert!(args.watch_enabled());
        assert!(args.keep_screen_awake_enabled());
        assert!(args.wifi_doctor_enabled());
    }

    #[test]
    fn reconnect_endpoints_match_tracked_mdns_serial() {
        let services = [
            mdns_connect_service("adb-pixel-one", "192.168.68.59:36375"),
            mdns_connect_service("adb-pixel-two", "192.168.68.99:40222"),
        ];

        assert_eq!(
            reconnect_endpoints_from_services("adb-pixel-one._adb-tls-connect._tcp", &services),
            vec!["192.168.68.59:36375"]
        );
    }

    #[test]
    fn reconnect_endpoints_do_not_fallback_for_unknown_mdns_serial() {
        let services = [
            mdns_connect_service("adb-pixel-one", "192.168.68.59:36375"),
            mdns_connect_service("adb-pixel-two", "192.168.68.99:40222"),
        ];

        assert_eq!(
            reconnect_endpoints_from_services("adb-missing._adb-tls-connect._tcp", &services),
            Vec::<String>::new()
        );
    }

    #[test]
    fn reconnect_endpoints_still_match_ip_serial_by_host() {
        let services = [
            mdns_connect_service("adb-pixel-one", "192.168.68.59:36375"),
            mdns_connect_service("adb-pixel-two", "192.168.68.99:40222"),
        ];

        assert_eq!(
            reconnect_endpoints_from_services("192.168.68.59:40123", &services),
            vec!["192.168.68.59:36375"]
        );
    }

    #[test]
    fn reconnect_endpoints_do_not_fallback_for_ip_serial_without_same_host() {
        let services = [
            mdns_connect_service("adb-pixel-one", "192.168.68.59:36375"),
            mdns_connect_service("adb-pixel-two", "192.168.68.99:40222"),
        ];

        assert_eq!(
            reconnect_endpoints_from_services("192.168.68.42:40123", &services),
            Vec::<String>::new()
        );
    }

    #[test]
    fn strict_watch_match_rejects_unrelated_sole_new_device() {
        let devices = [adb_device("R5CT123ABC")];

        assert!(
            strict_ready_device_for_tracked_serial(&devices, "192.168.68.59:36375", &[]).is_none()
        );
    }

    #[test]
    fn strict_watch_match_accepts_same_host_wireless_device() {
        let devices = [adb_device("192.168.68.59:40123")];

        let matched = strict_ready_device_for_tracked_serial(&devices, "192.168.68.59:36375", &[])
            .expect("same-host wireless serial should match tracked endpoint");

        assert_eq!(matched.serial, "192.168.68.59:40123");
    }

    #[test]
    fn strict_watch_match_accepts_tracked_mdns_alias() {
        let service = mdns_connect_service("adb-pixel-one", "192.168.68.59:36375");
        let devices = [adb_device("adb-pixel-one._adb-tls-connect._tcp")];

        let matched = strict_ready_device_for_tracked_serial(
            &devices,
            "adb-pixel-one._adb-tls-connect._tcp",
            &[service],
        )
        .expect("matching mDNS serial should match tracked endpoint");

        assert_eq!(matched.serial, "adb-pixel-one._adb-tls-connect._tcp");
    }

    #[test]
    fn connect_only_closes_without_scrcpy_menu() {
        let args = Args::try_parse_from(["twin", "--connect-only"]).unwrap();

        assert_eq!(args.scrcpy_launch_mode(), ScrcpyLaunchMode::Menu);
        assert_eq!(
            connected_phone_action(&args).unwrap(),
            ConnectedAction::Close
        );
        assert!(Args::try_parse_from(["twin", "--connect-only", "--background"]).is_err());
        assert!(Args::try_parse_from(["twin", "--connect-only", "--stable"]).is_err());
    }

    #[test]
    fn scrcpy_actions_request_stay_awake_by_default() {
        let args = Args::try_parse_from(["twin"]).unwrap();

        assert!(should_request_stay_awake(
            &args,
            ConnectedAction::StartBackground
        ));
        assert!(should_request_stay_awake(
            &args,
            ConnectedAction::StartForeground
        ));
        assert!(!should_request_stay_awake(&args, ConnectedAction::Close));
    }

    fn mdns_connect_service(instance: &str, address: &str) -> adb::MdnsService {
        adb::MdnsService {
            instance: instance.to_string(),
            service_type: "_adb-tls-connect._tcp".to_string(),
            address: address.to_string(),
        }
    }

    fn adb_device(serial: &str) -> adb::AdbDevice {
        adb::AdbDevice {
            serial: serial.to_string(),
            state: adb::DeviceState::Device,
            product: None,
            model: Some("Pixel_10_Pro".to_string()),
            device: None,
            transport_id: None,
        }
    }

    #[test]
    fn explicit_keep_screen_awake_applies_without_scrcpy() {
        let args = Args::try_parse_from(["twin", "--keep-screen-awake"]).unwrap();

        assert!(should_request_stay_awake(&args, ConnectedAction::Close));
    }

    #[test]
    fn normalizes_keepalive_settings() {
        let args = Args::try_parse_from([
            "twin",
            "--watch",
            "--keepalive-interval",
            "0",
            "--keepalive-failures",
            "0",
        ])
        .unwrap();

        assert_eq!(args.keepalive_interval(), Duration::from_secs(1));
        assert_eq!(args.keepalive_failures(), 1);
    }

    #[test]
    fn builds_scrcpy_options_from_args() {
        let default_args = Args::try_parse_from(["twin"]).unwrap();
        assert_eq!(default_args.scrcpy_options(), ScrcpyOptions::default());

        let custom_args = Args::try_parse_from([
            "twin",
            "--plain-window",
            "--always-on-top",
            "--window-title",
            "Ovi Pixel",
            "--window-width",
            "443",
            "--window-height",
            "989",
        ])
        .unwrap();

        assert_eq!(
            custom_args.scrcpy_options(),
            ScrcpyOptions {
                borderless: false,
                always_on_top: true,
                window_title: "Ovi Pixel".to_string(),
                window_width: 443,
                window_height: 989,
                ..ScrcpyOptions::default()
            }
        );
    }

    #[test]
    fn parses_explicit_device_serial() {
        let args = Args::try_parse_from(["twin", "--device-serial", "R5CT123ABC", "--background"])
            .unwrap();

        assert_eq!(args.device_serial.as_deref(), Some("R5CT123ABC"));
        assert_eq!(args.scrcpy_launch_mode(), ScrcpyLaunchMode::Background);
    }

    #[test]
    fn rejects_conflicting_scrcpy_launch_flags() {
        assert!(Args::try_parse_from(["twin", "--background", "--foreground"]).is_err());
    }

    #[test]
    fn parses_completions_command() {
        let args = Args::try_parse_from(["twin", "completions", "zsh"]).unwrap();

        match args.command {
            Some(CliCommand::Completions(args)) => {
                assert_eq!(args.shell, CompletionShell::Zsh);
            }
            _ => panic!("expected completions command"),
        }
    }

    #[test]
    fn parses_app_command() {
        let args = Args::try_parse_from(["twin", "app"]).unwrap();
        assert!(matches!(args.command, Some(CliCommand::App)));
    }

    #[test]
    fn bounds_waits_so_deadlines_cannot_overflow() {
        assert!(Args::try_parse_from(["twin", "--timeout", &u64::MAX.to_string()]).is_err());
        assert!(
            Args::try_parse_from(["twin", "--keepalive-interval", &u64::MAX.to_string()]).is_err()
        );
        assert!(
            Args::try_parse_from(["twin", "--timeout", &(MAX_WAIT_SECONDS + 1).to_string()])
                .is_err()
        );

        let args =
            Args::try_parse_from(["twin", "--timeout", &MAX_WAIT_SECONDS.to_string()]).unwrap();
        let _deadline = Instant::now() + Duration::from_secs(args.timeout);
    }

    #[test]
    fn connect_only_watch_watches_without_scrcpy() {
        let args = Args::try_parse_from(["twin", "--connect-only", "--watch"]).unwrap();
        let action = connected_phone_action(&args).unwrap();

        assert_eq!(watch_plan(&args, action), Some(None));
    }

    #[test]
    fn watch_plan_follows_the_chosen_action() {
        let watch = Args::try_parse_from(["twin", "--watch"]).unwrap();
        assert_eq!(
            watch_plan(&watch, ConnectedAction::StartForeground),
            Some(Some(ScrcpyRunMode::Foreground))
        );
        assert_eq!(
            watch_plan(&watch, ConnectedAction::StartBackground),
            Some(Some(ScrcpyRunMode::Background))
        );
        // Close picked in the menu ends Twin, watch or not
        assert_eq!(watch_plan(&watch, ConnectedAction::Close), None);

        let plain = Args::try_parse_from(["twin"]).unwrap();
        assert_eq!(watch_plan(&plain, ConnectedAction::StartBackground), None);
    }

    #[test]
    fn no_scrcpy_check_skips_running_scrcpy() {
        let args = Args::try_parse_from([
            "twin",
            "--no-scrcpy-check",
            "--scrcpy",
            "/nonexistent/twin-test/scrcpy",
        ])
        .unwrap();

        let status = collect_scrcpy_status(&args, None);

        assert!(status.available);
        assert_eq!(status.version, None);
        assert!(status.warnings.is_empty(), "{:?}", status.warnings);
    }

    #[cfg(unix)]
    #[test]
    fn dropping_the_supervised_child_kills_it() {
        let child = ProcessCommand::new("sleep").arg("30").spawn().unwrap();
        let pid = child.id().to_string();
        let mut supervised = SupervisedChild::default();
        supervised.start(child);
        assert!(supervised.is_running());

        drop(supervised);

        let alive = ProcessCommand::new("kill")
            .args(["-0", &pid])
            .stderr(Stdio::null())
            .status()
            .unwrap();
        assert!(!alive.success());
    }

    #[cfg(unix)]
    #[test]
    fn supervised_child_reports_its_exit_once() {
        let child = ProcessCommand::new("true").spawn().unwrap();
        let mut supervised = SupervisedChild::default();
        supervised.start(child);

        let started = Instant::now();
        let status = loop {
            if let Some(status) = supervised.exited().unwrap() {
                break status;
            }
            assert!(started.elapsed() < Duration::from_secs(5));
            thread::sleep(Duration::from_millis(10));
        };

        assert!(status.success());
        assert!(!supervised.is_running());
        assert!(supervised.exited().unwrap().is_none());
    }

    #[test]
    fn validates_ipv4_endpoint_shape() {
        assert!(is_plausible_endpoint("192.168.68.54:42209"));
        assert!(is_plausible_endpoint("localhost:5555"));
        assert!(!is_plausible_endpoint(":5555"));
        assert!(!is_plausible_endpoint("192.168.68.54:0"));
        assert!(!is_plausible_endpoint("192.168.68.54"));
        assert!(!is_plausible_endpoint("192.168.68.54:notaport"));
        assert!(!is_plausible_endpoint("192.168.68.54:70000"));
        assert!(!is_plausible_endpoint("192.168.68.54:42209 extra"));
    }

    #[test]
    fn wait_and_logs_accept_both_match_and_pattern_flags() {
        let wait_match = Args::try_parse_from(["twin", "wait", "--match", "ERR"]).unwrap();
        assert!(matches!(
            wait_match.command,
            Some(CliCommand::Wait {
                pattern: Some(ref p),
                ..
            }) if p == "ERR"
        ));
        let wait_pat = Args::try_parse_from(["twin", "wait", "--pattern", "ERR"]).unwrap();
        assert!(matches!(
            wait_pat.command,
            Some(CliCommand::Wait {
                pattern: Some(ref p),
                ..
            }) if p == "ERR"
        ));
        let logs_match = Args::try_parse_from(["twin", "logs", "watch", "--match", "NFC"]).unwrap();
        assert!(matches!(
            logs_match.command,
            Some(CliCommand::Logs {
                pattern: Some(ref p),
                ..
            }) if p == "NFC"
        ));
        let logs_pat = Args::try_parse_from(["twin", "logs", "watch", "--pattern", "NFC"]).unwrap();
        assert!(matches!(
            logs_pat.command,
            Some(CliCommand::Logs {
                pattern: Some(ref p),
                ..
            }) if p == "NFC"
        ));
    }

    #[test]
    fn session_start_accepts_repeatable_process_and_raw_syslog_flags() {
        let parsed = Args::try_parse_from([
            "twin",
            "session",
            "start",
            "qa-ios",
            "--process",
            "Bitkit",
            "--process",
            "BitkitNotification",
            "--raw-syslog",
        ])
        .unwrap();
        assert!(matches!(
            parsed.command,
            Some(CliCommand::Session {
                command: agent::SessionCommand::Start {
                    name: Some(ref n),
                    ref processes,
                    raw_syslog: true,
                    no_logs: false,
                    ..
                }
            }) if n == "qa-ios" && processes == &vec!["Bitkit".to_string(), "BitkitNotification".to_string()]
        ));
    }
}
