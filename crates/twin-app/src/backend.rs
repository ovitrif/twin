//! Background workers: status polling, QR pairing, and scrcpy mirrors.
//! All state lives in `Shared` behind a mutex; workers repaint the UI on change.

use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use eframe::egui::Context;
use twin_core::adb::{self, Adb, AndroidDeviceMeta};
use twin_core::dmb::{Dmb, Iphone, PairOptions};
use twin_core::dnssd::{self, DiscoveredConnectDevice};
use twin_core::emulator::{self, Emulator};
use twin_core::pairing::{self, PairingCandidate};
use twin_core::pairing_flow::{
    self, AlreadyConnectedChoice, PairingEvent, PairingFlowDelegate, PairingProgressKind,
};
use twin_core::qr::{PairingQr, QrModules};
use twin_core::scrcpy::Scrcpy;
use twin_core::simulator::{self, Simctl, Simulator};
use twin_core::wifi;

use crate::mock;

const PAIRING_TIMEOUT: Duration = Duration::from_secs(120);
const STOP_TIMEOUT: Duration = Duration::from_secs(30);
static ADB_WORK_LOCK: Mutex<()> = Mutex::new(());
/// Serializes solo mirror and Side by side launches so a solo start cancelled
/// by promotion finishes closing cleanly before `spawn_pair` connects.
static MIRROR_SPAWN_LOCK: Mutex<()> = Mutex::new(());

pub use twin_core::pairing_flow::PairingProgress;

#[derive(Debug, Clone)]
pub struct ToolInfo {
    pub available: bool,
    pub detail: String,
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceInfo {
    pub serial: String,
    pub mirror_key: String,
    pub name: String,
    pub ready: bool,
    pub state: String,
    pub is_emulator: bool,
    /// Wear OS watch (`ro.build.characteristics` contains `watch`)
    pub is_watch: bool,
    /// The Android release, "16"; empty until the phone answers
    pub android_version: String,
    /// Connected over Wi-Fi rather than USB
    pub wireless: bool,
}

#[derive(Debug, Clone)]
pub struct AvdInfo {
    pub name: String,
    pub device: Option<DeviceInfo>,
}

impl AvdInfo {
    pub fn can_launch(&self, launching: bool) -> bool {
        self.device.is_none() && !launching
    }
}

/// Health of the local ADB daemon and wireless discovery path.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AdbHealth {
    /// Number of running `adb ... fork-server` processes (>1 causes USB contention)
    pub server_count: usize,
    /// Bonjour sees paired wireless devices while `adb mdns services` returned none
    pub mdns_wedged: bool,
    /// `adb connect` hit "No route to host" (macOS Local Network permission revoked)
    pub local_network_blocked: bool,
}

impl AdbHealth {
    pub fn has_issue(&self) -> bool {
        self.server_count > 1 || self.mdns_wedged || self.local_network_blocked
    }
}

#[derive(Debug, Clone)]
pub struct Snapshot {
    pub emulator: ToolInfo,
    /// What opens an Android phone's mirror: Twin Mirror, else scrcpy
    pub mirror: ToolInfo,
    /// Xcode's devicectl and CoreDevice, which iPhone mirroring needs
    pub xcode: ToolInfo,
    pub devices: Vec<DeviceInfo>,
    /// Paired Android phones and Wear OS watches advertising wireless debugging via Bonjour
    pub nearby_wireless: Vec<DiscoveredConnectDevice>,
    pub adb_health: AdbHealth,
    /// Cached `Twin Mirror` Downloads folder access (`None` if never checked yet)
    pub downloads_granted: Option<bool>,
    pub avds: Vec<AvdInfo>,
    /// iPhones on USB, when dmb is installed.
    pub iphones: Vec<Iphone>,
    /// iOS simulators that are running
    pub simulators: Vec<Simulator>,
}

#[derive(Debug, Clone)]
pub enum PairingPhase {
    Qr {
        modules: QrModules,
        progress: PairingProgress,
    },
    Connecting {
        progress: PairingProgress,
    },
    Failed {
        message: String,
    },
    /// Pairing succeeded; the page shows this briefly before returning to the
    /// device list, so the way back reads as a step back.
    Paired {
        device_name: String,
        at: Instant,
    },
}

pub struct PairMirror {
    /// The two devices' mirror keys, left first, so both rows read as mirroring
    pub keys: [String; 2],
    /// Which of the two Twin shows; one stopped from its own row is hidden
    pub shown: [bool; 2],
    /// Notification target for `dmb pane` (iPhone UDID or right-pane serial)
    pair_id: String,
    child: Child,
}

impl PairMirror {
    /// The keys of the phones Twin shows
    pub fn shown_keys(&self) -> Vec<String> {
        self.keys
            .iter()
            .zip(self.shown)
            .filter(|(_, shown)| *shown)
            .map(|(key, _)| key.clone())
            .collect()
    }
}

/// A side by side window still opening, tagged with a monotonic start id so a
/// stop-and-restart during graceful handoff cannot match an earlier start.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StartingPair {
    id: u64,
    pub keys: [String; 2],
}

pub struct PairingSession {
    pub phase: PairingPhase,
    pub cancel: Arc<AtomicBool>,
}

#[derive(Default)]
pub struct Shared {
    pub snapshot: Option<Snapshot>,
    pub device_connected: bool,
    refresh: RefreshQueue,
    /// The slow iPhone and simulator lookups of a refresh are still running
    apple_lookup_running: bool,
    /// The Bonjour wireless discovery and ADB health probe is running
    wireless_lookup_running: bool,
    /// Mirrors `Settings::auto_reconnect`: auto-connect discovered Bonjour Wi-Fi devices
    pub auto_reconnect: bool,
    /// Wireless endpoints/serials currently connecting or reconnecting
    pub connecting_wireless: HashSet<String>,
    /// Whether an ADB server restart is currently in progress
    pub restarting_adb: bool,
    /// Set when `adb connect` hits "No route to host" (macOS Local Network revoked)
    pub local_network_blocked: bool,
    pub logs: Vec<String>,
    /// Counts lines logged, so a view of the logs knows when it is stale
    pub logs_written: u64,
    pub logged_tool_warnings: HashSet<String>,
    pub pairing: Option<PairingSession>,
    /// Devices advertising `_adb-tls-pairing._tcp` while the Pairing code form is open
    pub pairing_candidates: Vec<PairingCandidate>,
    pub pairing_discovering: bool,
    pairing_discovery_cancel: Option<Arc<AtomicBool>>,
    pub mirrors: HashMap<String, Child>,
    /// Side by side: one window for an Android phone and an iPhone
    pub pair: Option<PairMirror>,
    /// The two phones' keys of a side by side window still opening
    pub starting_pair: Option<StartingPair>,
    next_pair_start_id: u64,
    pub starting_mirrors: HashSet<String>,
    pub starting_avds: HashSet<String>,
    pub deleting_avds: HashSet<String>,
    /// Emulators (by AVD name) and simulators (by udid) shutting down
    pub stopping: HashMap<String, Instant>,
    /// Phones "paired" by the mock pairing flow, listed with the real ones.
    pub mock_devices: Vec<DeviceInfo>,
    /// Bumped when an AVD is deleted, so a status refresh that read the AVD
    /// list before the deletion finished does not bring it back.
    pub avd_generation: u64,
}

impl Shared {
    pub fn log(&mut self, line: impl AsRef<str>) {
        self.logs.push(format!("[{}] {}", clock(), line.as_ref()));
        self.logs_written += 1;

        let overflow = self.logs.len().saturating_sub(600);
        if overflow > 0 {
            self.logs.drain(..overflow);
        }
    }

    fn log_tool_warnings(&mut self, warnings: &[String]) {
        for warning in warnings {
            if self.logged_tool_warnings.insert(warning.clone()) {
                self.log(warning);
            }
        }
    }

    fn pairing_busy(&self) -> bool {
        matches!(
            self.pairing.as_ref().map(|session| &session.phase),
            Some(PairingPhase::Qr { .. } | PairingPhase::Connecting { .. })
        )
    }
}

fn clock() -> String {
    let now = SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let local_offset = local_utc_offset_seconds();
    let day_seconds = ((now as i64 + local_offset).rem_euclid(86_400)) as u64;

    format!(
        "{:02}:{:02}:{:02}",
        day_seconds / 3600,
        (day_seconds / 60) % 60,
        day_seconds % 60
    )
}

fn local_utc_offset_seconds() -> i64 {
    use std::sync::OnceLock;

    static OFFSET: OnceLock<i64> = OnceLock::new();

    // `date +%z` once at startup avoids a chrono dependency for log timestamps.
    *OFFSET.get_or_init(|| {
        std::process::Command::new("date")
            .arg("+%z")
            .output()
            .ok()
            .and_then(|output| String::from_utf8(output.stdout).ok())
            .and_then(|raw| parse_utc_offset(&raw))
            .unwrap_or(0)
    })
}

/// `date +%z` output such as `+0100` or `-0330`, in seconds; `None` for
/// anything else, empty output included
fn parse_utc_offset(raw: &str) -> Option<i64> {
    let raw = raw.trim();
    let sign = raw.get(..1)?;
    let digits = raw.get(1..)?;
    let hours: i64 = digits.get(0..2)?.parse().ok()?;
    let minutes: i64 = digits.get(2..4)?.parse().ok()?;
    let offset = hours * 3600 + minutes * 60;
    match sign {
        "-" => Some(-offset),
        "+" => Some(offset),
        _ => None,
    }
}

/// One status refresh at a time. A full one asked for while another runs
/// waits for it, once; a light probe asked for then adds nothing.
#[derive(Default)]
struct RefreshQueue {
    running: bool,
    pending: bool,
}

impl RefreshQueue {
    /// Whether a refresh starts now; `full` is a full status refresh, not
    /// the menu bar's light probe
    fn request(&mut self, full: bool) -> bool {
        if !self.running {
            self.running = true;
            return true;
        }
        self.pending |= full;
        false
    }

    /// Ends the running refresh; true when a full one waits to start
    fn finish(&mut self) -> bool {
        self.running = false;
        std::mem::take(&mut self.pending)
    }
}

/// Runs its closure when dropped, also when the thread unwinds
struct OnDrop<F: FnOnce()>(Option<F>);

impl<F: FnOnce()> Drop for OnDrop<F> {
    fn drop(&mut self) {
        if let Some(run) = self.0.take() {
            run();
        }
    }
}

/// Ends the running refresh when dropped, then starts the one that waited
fn refresh_guard(shared: Arc<Mutex<Shared>>, ctx: Context) -> OnDrop<impl FnOnce()> {
    OnDrop(Some(move || {
        let rerun = shared
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .refresh
            .finish();
        if rerun && !thread::panicking() {
            refresh_status(shared, ctx);
        }
    }))
}

pub fn refresh_status(shared: Arc<Mutex<Shared>>, ctx: Context) {
    let (avd_generation, lookup_apple, lookup_wireless, auto_reconnect) = {
        let mut state = shared.lock().unwrap();
        if state.pairing_busy() || !state.refresh.request(true) {
            return;
        }
        // A lookup still running from an earlier refresh fills in for this
        // one too, rather than starting another dmb
        let lookup_apple = !std::mem::replace(&mut state.apple_lookup_running, true);
        let lookup_wireless = !std::mem::replace(&mut state.wireless_lookup_running, true);
        (
            state.avd_generation,
            lookup_apple,
            lookup_wireless,
            state.auto_reconnect,
        )
    };
    ctx.request_repaint();

    thread::spawn(move || {
        let refresh = refresh_guard(shared.clone(), ctx.clone());
        let apple_done = lookup_apple.then(|| {
            let shared = shared.clone();
            OnDrop(Some(move || {
                shared
                    .lock()
                    .unwrap_or_else(std::sync::PoisonError::into_inner)
                    .apple_lookup_running = false;
            }))
        });
        let (mut snapshot, lookups, adb_mdns_count) = collect_snapshot(lookup_apple);
        if lookup_wireless {
            let shared_w = shared.clone();
            let ctx_w = ctx.clone();
            let ready_devices = snapshot.devices.clone();
            thread::spawn(move || {
                let _wireless_done = OnDrop(Some({
                    let shared = shared_w.clone();
                    move || {
                        shared
                            .lock()
                            .unwrap_or_else(std::sync::PoisonError::into_inner)
                            .wireless_lookup_running = false;
                    }
                }));
                probe_wireless_and_health(
                    shared_w,
                    ctx_w,
                    ready_devices,
                    adb_mdns_count,
                    auto_reconnect,
                );
            });
        }
        if lookups.as_ref().is_some_and(|lookups| !lookups.finished()) {
            std::thread::sleep(Duration::from_millis(300));
        }
        let lookups = match lookups {
            Some(lookups) if lookups.finished() => {
                let (iphones, simulators) = lookups.join();
                let mut state = shared.lock().unwrap();
                if let Some(current) = &state.snapshot {
                    snapshot.nearby_wireless = current.nearby_wireless.clone();
                    snapshot.adb_health = current.adb_health.clone();
                }
                snapshot.adb_health.local_network_blocked |= state.local_network_blocked;
                publish_snapshot(&mut state, snapshot, avd_generation);
                merge_apple_lookups(&mut state, iphones, simulators);
                drop(state);
                ctx.request_repaint();
                return;
            }
            lookups => lookups,
        };
        // A hung iPhone lookup can take up to 20 s: show Android phones and
        // emulators first, with the iPhones and simulators seen last time
        let mut state = shared.lock().unwrap();
        if let Some(current) = &state.snapshot {
            snapshot.iphones = current.iphones.clone();
            snapshot.simulators = current.simulators.clone();
            snapshot.nearby_wireless = current.nearby_wireless.clone();
            snapshot.adb_health = current.adb_health.clone();
        }
        snapshot.adb_health.local_network_blocked |= state.local_network_blocked;
        publish_snapshot(&mut state, snapshot, avd_generation);
        drop(state);
        ctx.request_repaint();
        // Refreshes asked for meanwhile need not wait for Xcode's tools
        drop(refresh);

        if let Some(lookups) = lookups {
            let (iphones, simulators) = lookups.join();
            let mut state = shared.lock().unwrap();
            merge_apple_lookups(&mut state, iphones, simulators);
            drop(state);
            ctx.request_repaint();
        }
        drop(apple_done);
    });
}

/// Puts a fresh snapshot in place, its iPhones and simulators those seen
/// last unless `merge_apple_lookups` follows
fn publish_snapshot(state: &mut Shared, mut snapshot: Snapshot, avd_generation: u64) {
    if state.avd_generation != avd_generation
        && let Some(current) = &state.snapshot
    {
        snapshot.avds = current.avds.clone();
    }
    snapshot.devices.extend(state.mock_devices.iter().cloned());
    if mock::demo_devices() {
        add_demo_devices(&mut snapshot);
    }
    // An emulator adb lists has started, booted or not
    state.starting_avds.retain(|name| {
        !snapshot
            .avds
            .iter()
            .any(|avd| &avd.name == name && avd.device.is_some())
    });
    state.reap_finished_mirrors();
    state.log_tool_warnings(&snapshot.mirror.warnings);
    state.device_connected = snapshot_connected(&snapshot);
    state.snapshot = Some(snapshot);
}

/// Fresh iPhones and simulators into the snapshot shown now, which may be
/// newer than the refresh that looked them up: only these two lists change
fn merge_apple_lookups(state: &mut Shared, iphones: Vec<Iphone>, simulators: Vec<Simulator>) {
    let Some(snapshot) = state.snapshot.as_mut() else {
        return;
    };
    snapshot.iphones = iphones;
    snapshot.simulators = simulators;
    if mock::demo_devices() {
        add_demo_apple_devices(snapshot);
    }
    // A shutdown is done once its emulator or simulator is gone; AVDs and
    // simulators share the map, so both lists are current here
    state.stopping.retain(|key, since| {
        let present = snapshot
            .avds
            .iter()
            .any(|avd| &avd.name == key && avd.device.is_some())
            || snapshot.simulators.iter().any(|sim| &sim.udid == key);
        // One that outlives its shutdown gets its Stop button back
        present && since.elapsed() < STOP_TIMEOUT
    });
    state.device_connected = snapshot_connected(snapshot);
}

/// Whether the menu bar icon shows a phone: a ready Android one or an iPhone
fn snapshot_connected(snapshot: &Snapshot) -> bool {
    snapshot.devices.iter().any(|device| device.ready) || !snapshot.iphones.is_empty()
}

/// Refresh only the state needed by the menu bar icon while the popover is
/// hidden. The full status refresh also probes scrcpy and mDNS, so keeping the
/// background path to `adb devices` avoids unnecessary process churn.
pub fn refresh_connection_state(shared: Arc<Mutex<Shared>>, ctx: Context) {
    {
        let mut state = shared.lock().unwrap();
        if state.pairing_busy() || !state.refresh.request(false) {
            return;
        }
    }

    thread::spawn(move || {
        let _refresh = refresh_guard(shared.clone(), ctx.clone());
        let adb_ready = {
            let _adb_work = ADB_WORK_LOCK.lock().unwrap();
            Adb::resolve(None)
                .ok()
                .and_then(|adb| adb.devices().ok())
                .is_some_and(|devices| has_ready_adb_device(&devices))
        };

        let mut state = shared.lock().unwrap();
        // A mirror window closed while the popover was hidden
        let reaped = state.reap_finished_mirrors();
        // iPhones as the last full refresh saw them: asking dmb here would
        // run Xcode's slow tools every few seconds
        let connected = adb_ready
            || state
                .snapshot
                .as_ref()
                .is_some_and(|snapshot| !snapshot.iphones.is_empty());
        let changed = reaped || state.device_connected != connected;
        state.device_connected = connected;
        drop(state);
        if changed {
            ctx.request_repaint();
        }
    });
}

/// `TWIN_DEMO_DEVICES` (drive builds): a Wi-Fi Pixel and a running
/// emulator, for screenshots without real phones; `add_demo_apple_devices`
/// adds a USB iPhone and a simulator
fn add_demo_devices(snapshot: &mut Snapshot) {
    let device = |serial: &str, name: &str, emulator: bool, wireless: bool| DeviceInfo {
        serial: serial.to_string(),
        mirror_key: serial.to_string(),
        name: name.to_string(),
        ready: true,
        state: "device".to_string(),
        is_emulator: emulator,
        is_watch: false,
        android_version: "16".to_string(),
        wireless,
    };
    snapshot
        .devices
        .insert(0, device("192.168.1.40:37105", "Pixel 10 Pro", false, true));
    let running = device("emulator-5554", "Medium Phone", true, false);
    if let Some(avd) = snapshot
        .avds
        .iter_mut()
        .find(|avd| avd.name == "Medium_Phone")
    {
        avd.device = Some(running.clone());
    }
    snapshot.devices.push(running);
}

/// The demo iPhone and simulator (see `add_demo_devices`)
fn add_demo_apple_devices(snapshot: &mut Snapshot) {
    snapshot.iphones.insert(
        0,
        Iphone {
            udid: "00008150-DEMO".to_string(),
            name: "iPhone".to_string(),
            model: "iPhone Air".to_string(),
            os_version: "27.0".to_string(),
        },
    );
    snapshot.simulators = vec![Simulator {
        udid: "SIM-DEMO".to_string(),
        name: "iPhone 17 Pro".to_string(),
        runtime: "iOS 27.0".to_string(),
    }];
}

/// The iPhone and simulator lookups still running when adb's part is done
struct AppleLookups {
    iphones: thread::JoinHandle<Vec<Iphone>>,
    simulators: thread::JoinHandle<Vec<Simulator>>,
}

impl AppleLookups {
    fn finished(&self) -> bool {
        self.iphones.is_finished() && self.simulators.is_finished()
    }

    fn join(self) -> (Vec<Iphone>, Vec<Simulator>) {
        (
            self.iphones.join().unwrap_or_default(),
            self.simulators.join().unwrap_or_default(),
        )
    }
}

/// Everything adb and the emulator know, with iPhones and simulators still
/// being looked up when `lookup_apple` asks; they fill in when
/// `AppleLookups` finishes
fn collect_snapshot(lookup_apple: bool) -> (Snapshot, Option<AppleLookups>, usize) {
    // iPhones and simulators come from Xcode's tools, which can be slow;
    // ask them alongside adb rather than after it
    let xcode = xcode_info();
    let lookups = lookup_apple.then(|| {
        // dmb lists iPhones through /usr/bin/xcrun, which asks a Mac without
        // Xcode to install the developer tools
        let has_xcode = xcode.available;
        let iphones = thread::spawn(move || {
            if !has_xcode {
                return Vec::new();
            }
            Dmb::resolve()
                .and_then(|dmb| dmb.iphones())
                .unwrap_or_default()
        });
        let simctl = xcode_simctl(&xcode);
        let simulators = thread::spawn(move || {
            simctl
                .and_then(|simctl| simctl.booted().ok())
                .unwrap_or_default()
        });
        AppleLookups {
            iphones,
            simulators,
        }
    });
    let emulator_handle = Emulator::resolve(None);
    let (emulator_info, avds) = match &emulator_handle {
        Ok(emulator) => match emulator.list_avds() {
            Ok(avds) => (
                ToolInfo {
                    available: true,
                    detail: emulator.path().display().to_string(),
                    warnings: Vec::new(),
                },
                avds,
            ),
            Err(error) => (
                ToolInfo {
                    available: false,
                    detail: format!("{error:#}"),
                    warnings: Vec::new(),
                },
                Vec::new(),
            ),
        },
        Err(error) => (
            ToolInfo {
                available: false,
                detail: format!("{error:#}"),
                warnings: Vec::new(),
            },
            Vec::new(),
        ),
    };

    let _adb_work = ADB_WORK_LOCK.lock().unwrap();
    let adb_handle = Adb::resolve(None);

    let adb_info = match &adb_handle {
        Ok(adb) => match adb.version() {
            Ok(output) => ToolInfo {
                available: true,
                detail: output
                    .combined_output()
                    .lines()
                    .map(str::trim)
                    .find(|line| !line.is_empty())
                    .unwrap_or("available")
                    .to_string(),
                warnings: Vec::new(),
            },
            Err(error) => ToolInfo {
                available: false,
                detail: format!("{error:#}"),
                warnings: Vec::new(),
            },
        },
        Err(error) => ToolInfo {
            available: false,
            detail: format!("{error:#}"),
            warnings: Vec::new(),
        },
    };

    // Twin Mirror needs no scrcpy; a dev build without it falls back to one
    let mirror_info = match Dmb::resolve() {
        Ok(dmb) => ToolInfo {
            available: true,
            detail: dmb.path().display().to_string(),
            warnings: Vec::new(),
        },
        Err(_) => scrcpy_info(),
    };

    let (devices, running_avds, adb_mdns_count) = adb_handle
        .as_ref()
        .ok()
        .filter(|_| adb_info.available)
        .and_then(|adb| {
            let devices = adb.devices().ok()?;
            forget_android_versions(&devices);
            let running_avds = devices
                .iter()
                .filter(|device| device.serial.starts_with("emulator-"))
                .filter_map(|device| {
                    adb.emulator_avd_name(&device.serial)
                        .ok()
                        .map(|name| (device.serial.clone(), name))
                })
                .collect::<HashMap<_, _>>();
            let services = adb.mdns_services().unwrap_or_default();
            let mdns_count = services.len();
            let devices: Vec<_> = adb::dedupe_ready_devices(devices, &services)
                .into_iter()
                .map(|device| {
                    let name = running_avds
                        .get(&device.serial)
                        .map(|name| name.replace('_', " "))
                        .or_else(|| device.model.as_deref().map(|model| model.replace('_', " ")))
                        .unwrap_or_else(|| device.serial.clone());
                    let meta = if device.state == adb::DeviceState::Device {
                        android_device_meta(adb, &device.serial)
                    } else {
                        AndroidDeviceMeta {
                            version: String::new(),
                            is_watch: false,
                        }
                    };
                    let emulator = is_emulator(&device);
                    let watch = !emulator && (meta.is_watch || is_watch_name(&name));
                    DeviceInfo {
                        name,
                        mirror_key: mirror_key_for_device(&device, &services),
                        ready: device.state == adb::DeviceState::Device,
                        state: state_label(&device.state).to_string(),
                        is_emulator: emulator,
                        is_watch: watch,
                        android_version: meta.version,
                        wireless: is_wireless(&device.serial),
                        serial: device.serial,
                    }
                })
                .collect();

            Some((devices, running_avds, mdns_count))
        })
        .unwrap_or_default();
    let avds = avd_rows(avds, &devices, &running_avds);
    // adb is done: iPhones and simulators don't hold up pairing or the
    // menu bar probe
    drop(_adb_work);

    (
        Snapshot {
            emulator: emulator_info,
            mirror: mirror_info,
            xcode,
            devices,
            nearby_wireless: Vec::new(),
            adb_health: AdbHealth::default(),
            downloads_granted: twin_core::dmb::read_downloads_permission_state(),
            avds,
            iphones: Vec::new(),
            simulators: Vec::new(),
        },
        lookups,
        adb_mdns_count,
    )
}

/// A scrcpy on PATH, for a build without Twin Mirror
fn scrcpy_info() -> ToolInfo {
    match Scrcpy::resolve(None, false) {
        Ok(scrcpy) => {
            let diagnostics = scrcpy.diagnostics(&Default::default());
            let detail = match diagnostics.version_line {
                Some(version) if !version.is_empty() => {
                    format!("{} ({})", version, scrcpy.path().display())
                }
                _ => scrcpy.path().display().to_string(),
            };

            ToolInfo {
                available: true,
                detail,
                warnings: diagnostics.warnings,
            }
        }
        Err(_) => ToolInfo {
            available: false,
            detail: "Not found".to_string(),
            warnings: Vec::new(),
        },
    }
}

/// Xcode's devicectl and the CoreDevice services it installs on its first
/// launch, which iPhone mirroring needs. Looked up by path: `xcrun` on a Mac
/// without developer tools would show macOS's install prompt.
fn xcode_info() -> ToolInfo {
    let devicectl = std::fs::read_dir("/Applications")
        .into_iter()
        .flatten()
        .flatten()
        .map(|entry| entry.path())
        .filter(|app| {
            app.file_name()
                .and_then(|name| name.to_str())
                .is_some_and(|name| name.starts_with("Xcode") && name.ends_with(".app"))
        })
        .map(|app| app.join("Contents/Developer/usr/bin/devicectl"))
        .find(|path| path.is_file());
    let core_device =
        std::path::Path::new("/Library/Developer/PrivateFrameworks/CoreDevice.framework").exists();
    match devicectl {
        Some(path) => ToolInfo {
            available: true,
            detail: path.display().to_string(),
            warnings: if core_device {
                Vec::new()
            } else {
                vec!["Open Xcode once to set up iPhone support".to_string()]
            },
        },
        None => ToolInfo {
            available: false,
            detail: "For iPhones".to_string(),
            warnings: Vec::new(),
        },
    }
}

fn avd_rows(
    names: Vec<String>,
    devices: &[DeviceInfo],
    running_avds: &HashMap<String, String>,
) -> Vec<AvdInfo> {
    let mut avds: Vec<_> = names
        .into_iter()
        .map(|name| AvdInfo { name, device: None })
        .collect();

    for device in devices.iter().filter(|device| device.is_emulator) {
        let name = running_avds.get(&device.serial);
        if let Some(avd) = avds.iter_mut().find(|avd| Some(&avd.name) == name) {
            // Multiple instances of the same AVD still occupy one row. Prefer
            // a ready instance if another is offline.
            if avd.device.is_none() || device.ready {
                avd.device = Some(device.clone());
            }
        } else {
            // Keep externally started emulators visible even if AVD discovery
            // or the name lookup is unavailable.
            avds.push(AvdInfo {
                name: name.cloned().unwrap_or_else(|| device.name.clone()),
                device: Some(device.clone()),
            });
        }
    }

    avds
}

/// A device's Android release and Wear OS flag, asked once per serial: they
/// cannot change while the device stays connected
fn android_device_meta(adb: &Adb, serial: &str) -> AndroidDeviceMeta {
    let cached = ANDROID_DEVICE_META
        .lock()
        .unwrap()
        .get_or_insert_with(HashMap::new)
        .get(serial)
        .cloned();
    if let Some(meta) = cached {
        return meta;
    }
    // A device that doesn't answer is asked again only after it reconnects,
    // not on every refresh
    let meta = adb
        .android_device_meta(serial)
        .unwrap_or(AndroidDeviceMeta {
            version: String::new(),
            is_watch: false,
        });
    ANDROID_DEVICE_META
        .lock()
        .unwrap()
        .get_or_insert_with(HashMap::new)
        .insert(serial.to_string(), meta.clone());
    meta
}

/// Fallback watch detection from the ADB model string before `getprop` answers
fn is_watch_name(name: &str) -> bool {
    name.to_ascii_lowercase().contains("watch")
}

/// Android metadata by serial, for the devices adb lists now; one that
/// leaves is asked again when it returns, after an update say
static ANDROID_DEVICE_META: Mutex<Option<HashMap<String, AndroidDeviceMeta>>> = Mutex::new(None);

fn forget_android_versions(listed: &[adb::AdbDevice]) {
    if let Some(versions) = ANDROID_DEVICE_META.lock().unwrap().as_mut() {
        versions.retain(|serial, _| listed.iter().any(|device| &device.serial == serial));
    }
}

/// A serial adb gives a phone on Wi-Fi: an address with a port, or an mDNS
/// service name
fn is_wireless(serial: &str) -> bool {
    !serial.starts_with("emulator-")
        && (serial.contains(':') || adb::is_mdns_wireless_serial(serial))
}

/// The Xcode app `xcode` found, from its devicectl path
pub fn xcode_app(xcode: &ToolInfo) -> Option<std::path::PathBuf> {
    if !xcode.available {
        return None;
    }
    // detail is …/Xcode.app/Contents/Developer/usr/bin/devicectl
    let app = std::path::Path::new(&xcode.detail).ancestors().nth(5)?;
    app.extension()
        .is_some_and(|extension| extension == "app")
        .then(|| app.to_path_buf())
}

/// simctl in the Xcode `xcode` found, never through `xcrun`
fn xcode_simctl(xcode: &ToolInfo) -> Option<Simctl> {
    if !xcode.available {
        return None;
    }
    // detail is …/Xcode.app/Contents/Developer/usr/bin/devicectl
    let developer = std::path::Path::new(&xcode.detail).ancestors().nth(3)?;
    Simctl::in_developer_dir(developer)
}

/// Shuts an emulator down
pub fn stop_avd(shared: Arc<Mutex<Shared>>, ctx: Context, name: String, serial: String) {
    if shared
        .lock()
        .unwrap()
        .stopping
        .insert(name.clone(), Instant::now())
        .is_some()
    {
        return;
    }
    ctx.request_repaint();
    thread::spawn(move || {
        let result = Adb::resolve(None).and_then(|adb| adb.emu_kill(&serial));
        let mut state = shared.lock().unwrap();
        match result {
            Ok(()) => state.log(format!("Stopping AVD {name}")),
            Err(error) => {
                state.stopping.remove(&name);
                state.log(format!("Could not stop AVD {name}: {error:#}"));
            }
        }
        drop(state);
        ctx.request_repaint();
        refresh_status(shared, ctx);
    });
}

/// Shuts an iOS simulator down
pub fn stop_simulator(shared: Arc<Mutex<Shared>>, ctx: Context, sim: Simulator) {
    let simctl = {
        let mut state = shared.lock().unwrap();
        let Some(simctl) = state
            .snapshot
            .as_ref()
            .and_then(|snapshot| xcode_simctl(&snapshot.xcode))
        else {
            return;
        };
        if state
            .stopping
            .insert(sim.udid.clone(), Instant::now())
            .is_some()
        {
            return;
        }
        simctl
    };
    ctx.request_repaint();
    thread::spawn(move || {
        let result = simctl.shutdown(&sim.udid);
        let mut state = shared.lock().unwrap();
        // A done shutdown stays marked until a refresh no longer lists it,
        // so a refresh already under way can't show it running again
        if result.is_err() {
            state.stopping.remove(&sim.udid);
        }
        match result {
            Ok(()) => {
                if let Some(snapshot) = &mut state.snapshot {
                    snapshot.simulators.retain(|other| other.udid != sim.udid);
                }
                state.log(format!("Shut down simulator {}", sim.name));
            }
            Err(error) => state.log(format!("Could not shut down {}: {error:#}", sim.name)),
        }
        drop(state);
        ctx.request_repaint();
        refresh_status(shared, ctx);
    });
}

/// Brings Simulator.app forward, off the UI thread
pub fn show_simulator(shared: &Arc<Mutex<Shared>>, sim: &Simulator) {
    let shared = shared.clone();
    let sim = sim.clone();
    thread::spawn(move || {
        if let Err(error) = simulator::show(&sim.udid) {
            shared
                .lock()
                .unwrap()
                .log(format!("Could not show {}: {error:#}", sim.name));
        }
    });
}

fn is_emulator(device: &adb::AdbDevice) -> bool {
    device.serial.starts_with("emulator-")
        || device
            .model
            .as_deref()
            .is_some_and(|model| model.contains("sdk_gphone"))
}

fn state_label(state: &adb::DeviceState) -> &str {
    match state {
        adb::DeviceState::Device => "device",
        adb::DeviceState::Offline => "offline",
        adb::DeviceState::Unauthorized => "unauthorized",
        adb::DeviceState::Other(value) => value,
    }
}

fn has_ready_adb_device(devices: &[adb::AdbDevice]) -> bool {
    devices
        .iter()
        .any(|device| device.state == adb::DeviceState::Device)
}

fn mirror_key_for_device(device: &adb::AdbDevice, services: &[adb::MdnsService]) -> String {
    if let Some(service) = services
        .iter()
        .filter(|service| service.is_connect_service())
        .find(|service| adb::device_matches_connect_service(device, service))
    {
        return adb::connect_service_serial(service);
    }

    if adb::is_mdns_wireless_serial(&device.serial) {
        return adb::normalize_mdns_serial(&device.serial);
    }

    device.serial.clone()
}

/// Ends a mirror's process: killed at once, so it never outlives a quit, and
/// reaped on its own thread, since waiting for it can block
fn end_child(mut child: Child) {
    let _ = child.kill();
    thread::spawn(move || {
        let _ = child.wait();
    });
}

/// Asks replaced solo mirrors to quit cleanly (SIGTERM) and waits briefly for
/// them to release their phone streams before opening Side by side.
fn stop_children_gracefully(children: Vec<Child>) {
    stop_children_gracefully_with_timeout(children, Duration::from_secs(2));
}

fn stop_children_gracefully_with_timeout(mut children: Vec<Child>, timeout: Duration) {
    if children.is_empty() {
        return;
    }
    #[cfg(unix)]
    for child in &mut children {
        let signaled = Command::new("/bin/kill")
            .args(["-TERM", &child.id().to_string()])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|status| status.success());
        if !signaled && !matches!(child.try_wait(), Ok(Some(_))) {
            let _ = child.kill();
        }
    }
    #[cfg(not(unix))]
    for child in &mut children {
        let _ = child.kill();
    }
    let deadline = Instant::now() + timeout;
    while !children.is_empty() && Instant::now() < deadline {
        children.retain_mut(|child| !matches!(child.try_wait(), Ok(Some(_))));
        if !children.is_empty() {
            thread::sleep(Duration::from_millis(25));
        }
    }
    for child in children {
        end_child(child);
    }
}

impl Shared {
    /// The keys of the phones in the side by side window, open or opening
    pub fn pair_keys(&self) -> Vec<String> {
        self.pair
            .as_ref()
            .map(|pair| &pair.keys)
            .or_else(|| self.starting_pair.as_ref().map(|pair| &pair.keys))
            .map(|keys| keys.to_vec())
            .unwrap_or_default()
    }

    /// Forgets mirrors whose window closed; true when any had
    pub fn reap_finished_mirrors(&mut self) -> bool {
        let mut finished = Vec::new();

        for (mirror_key, child) in self.mirrors.iter_mut() {
            if let Ok(Some(_)) = child.try_wait() {
                finished.push(mirror_key.clone());
            }
        }
        let mut reaped = !finished.is_empty();

        for mirror_key in finished {
            self.mirrors.remove(&mirror_key);
            self.log(format!("Mirror of {mirror_key} ended"));
        }

        if let Some(pair) = self.pair.as_mut()
            && let Ok(Some(_)) = pair.child.try_wait()
        {
            self.pair = None;
            self.log("Side by side ended");
            reaped = true;
        }
        reaped
    }
}

/// Resolves solo mirror options for a phone or Wear OS watch: empty titles fall
/// back to the connected device's name, and watches use a circular frame and
/// their configured watch height.
pub(crate) fn effective_mirror_options(
    device: &DeviceInfo,
    mut pair_options: PairOptions,
    watch_title: &str,
    watch_height: u32,
) -> PairOptions {
    if device.is_watch {
        pair_options.round = true;
        pair_options.height = watch_height;
        pair_options.android_title = crate::config::resolved_title(watch_title, &device.name);
    } else {
        pair_options.android_title =
            crate::config::resolved_title(&pair_options.android_title, &device.name);
    }
    pair_options
}

/// Cooldown so automatic Bonjour reconnects do not hammer a sleeping or unpaired device.
static AUTO_CONNECT_COOLDOWN: Mutex<Option<HashMap<String, Instant>>> = Mutex::new(None);
const AUTO_CONNECT_INTERVAL: Duration = Duration::from_secs(30);

fn hardware_serial_key(serial: &str) -> String {
    dnssd::hardware_serial_from_instance(serial).unwrap_or_else(|| serial.to_string())
}

fn device_already_online(dev: &DiscoveredConnectDevice, devices: &[DeviceInfo]) -> bool {
    let hw = dev.hardware_serial.as_deref();
    devices.iter().any(|d| {
        if !d.ready {
            return false;
        }
        if d.serial == dev.endpoint || d.serial.starts_with(&dev.instance) {
            return true;
        }
        if let Some(hw) = hw {
            return hardware_serial_key(&d.serial) == hw;
        }
        false
    })
}

fn count_adb_fork_servers() -> usize {
    #[cfg(unix)]
    {
        Command::new("pgrep")
            .args(["-f", "adb .*fork-server"])
            .stdin(Stdio::null())
            .output()
            .ok()
            .filter(|out| out.status.success())
            .map(|out| {
                String::from_utf8_lossy(&out.stdout)
                    .lines()
                    .filter(|l| !l.trim().is_empty())
                    .count()
            })
            .unwrap_or(0)
    }
    #[cfg(not(unix))]
    {
        0
    }
}

fn matching_offline_wireless_serial(
    dev: &DiscoveredConnectDevice,
    devices: &[DeviceInfo],
) -> Option<String> {
    let hw = dev.hardware_serial.as_deref();
    devices.iter().find_map(|d| {
        if d.ready || !d.wireless {
            return None;
        }
        let matches = d.serial == dev.endpoint
            || d.serial.starts_with(&dev.instance)
            || hw.is_some_and(|hw| hardware_serial_key(&d.serial) == hw);
        matches.then(|| d.serial.clone())
    })
}

fn probe_wireless_and_health(
    shared: Arc<Mutex<Shared>>,
    ctx: Context,
    devices: Vec<DeviceInfo>,
    adb_mdns_count: usize,
    auto_reconnect: bool,
) {
    let server_count = count_adb_fork_servers();
    let discovered =
        dnssd::discover_connect_devices(Duration::from_millis(1000)).unwrap_or_default();
    let unconnected: Vec<DiscoveredConnectDevice> = discovered
        .iter()
        .filter(|dev| !device_already_online(dev, &devices))
        .cloned()
        .collect();
    // Skip displaying a nearby row if the same device already appears as an offline
    // wireless row (which carries its own Link reconnect button).
    let nearby_to_display: Vec<DiscoveredConnectDevice> = unconnected
        .iter()
        .filter(|dev| matching_offline_wireless_serial(dev, &devices).is_none())
        .cloned()
        .collect();
    let mdns_wedged = !unconnected.is_empty() && adb_mdns_count == 0;

    let mut did_connect = false;
    let mut blocked = false;
    if auto_reconnect && !unconnected.is_empty() {
        let now = Instant::now();
        let to_try: Vec<DiscoveredConnectDevice> = {
            let mut guard = AUTO_CONNECT_COOLDOWN.lock().unwrap();
            let map = guard.get_or_insert_with(HashMap::new);
            unconnected
                .iter()
                .filter(|dev| {
                    map.get(&dev.endpoint)
                        .is_none_or(|last| now.duration_since(*last) >= AUTO_CONNECT_INTERVAL)
                })
                .cloned()
                .collect()
        };
        if !to_try.is_empty() {
            let _adb_work = ADB_WORK_LOCK.lock().unwrap();
            if let Ok(adb) = Adb::resolve(None) {
                for dev in to_try {
                    {
                        let mut guard = AUTO_CONNECT_COOLDOWN.lock().unwrap();
                        guard
                            .get_or_insert_with(HashMap::new)
                            .insert(dev.endpoint.clone(), Instant::now());
                    }
                    if let Some(stale) = matching_offline_wireless_serial(&dev, &devices) {
                        let _ = adb.disconnect(&stale);
                    }
                    match adb.connect(&dev.endpoint) {
                        Ok(out) => {
                            let combined = out.combined_output().to_ascii_lowercase();
                            if combined.contains("connected to") {
                                did_connect = true;
                                shared
                                    .lock()
                                    .unwrap()
                                    .log(format!("Auto-connected {} ({})", dev.name, dev.endpoint));
                            } else if combined.contains("no route to host") {
                                blocked = true;
                            }
                        }
                        Err(error) => {
                            if format!("{error:#}")
                                .to_ascii_lowercase()
                                .contains("no route to host")
                            {
                                blocked = true;
                            }
                        }
                    }
                }
            }
        }
    }

    {
        let mut state = shared.lock().unwrap();
        if blocked {
            state.local_network_blocked = true;
        }
        let local_network_blocked = state.local_network_blocked;
        if let Some(snapshot) = state.snapshot.as_mut() {
            snapshot.nearby_wireless = nearby_to_display;
            snapshot.adb_health = AdbHealth {
                server_count,
                mdns_wedged,
                local_network_blocked,
            };
        }
    }
    ctx.request_repaint();

    if did_connect {
        refresh_status(shared, ctx);
    }
}

/// Connects a nearby Bonjour wireless device or reconnects an offline wireless row.
pub fn connect_wireless(
    shared: Arc<Mutex<Shared>>,
    ctx: Context,
    endpoint_or_serial: String,
    stale_serial: Option<String>,
    name: String,
) {
    let key = stale_serial
        .clone()
        .unwrap_or_else(|| endpoint_or_serial.clone());
    {
        let mut state = shared.lock().unwrap();
        if !state.connecting_wireless.insert(key.clone()) {
            return;
        }
        state.log(format!("Connecting {name} over Wi-Fi…"));
    }
    ctx.request_repaint();

    thread::spawn(move || {
        let _done = OnDrop(Some({
            let shared = shared.clone();
            let key = key.clone();
            let ctx = ctx.clone();
            move || {
                shared
                    .lock()
                    .unwrap_or_else(std::sync::PoisonError::into_inner)
                    .connecting_wireless
                    .remove(&key);
                ctx.request_repaint();
            }
        }));

        let target = if let Some(stale) = stale_serial.as_deref() {
            let hw = hardware_serial_key(stale);
            dnssd::discover_connect_devices(Duration::from_millis(1200))
                .ok()
                .and_then(|list| {
                    list.into_iter().find(|d| {
                        d.hardware_serial.as_deref() == Some(hw.as_str())
                            || d.endpoint == endpoint_or_serial
                    })
                })
                .map(|d| d.endpoint)
                .unwrap_or_else(|| endpoint_or_serial.clone())
        } else {
            endpoint_or_serial.clone()
        };

        let result = {
            let _adb_work = ADB_WORK_LOCK.lock().unwrap();
            Adb::resolve(None).and_then(|adb| {
                if let Some(stale) = stale_serial.as_deref() {
                    let _ = adb.disconnect(stale);
                }
                adb.connect(&target)
            })
        };

        {
            let mut state = shared.lock().unwrap();
            match result {
                Ok(out) => {
                    let text = out.combined_output();
                    let lower = text.to_ascii_lowercase();
                    if lower.contains("connected to") {
                        state.local_network_blocked = false;
                        state.log(format!("Connected {name} ({target})"));
                    } else if lower.contains("no route to host") {
                        state.local_network_blocked = true;
                        state.log(format!(
                            "Connect {name} blocked on local network (No route to host) — try Restart ADB or check macOS Local Network permission"
                        ));
                    } else {
                        state.log(format!("Connect {name}: {}", text.trim()));
                    }
                }
                Err(error) => {
                    let msg = format!("{error:#}");
                    if msg.to_ascii_lowercase().contains("no route to host") {
                        state.local_network_blocked = true;
                    }
                    state.log(format!("Connect {name} failed: {msg}"));
                }
            }
        }
        ctx.request_repaint();
        refresh_status(shared, ctx);
    });
}

/// Restarts the local ADB server (and clears any stray duplicate ADB servers),
/// then refreshes device discovery and wireless auto-reconnect.
pub fn restart_adb(shared: Arc<Mutex<Shared>>, ctx: Context) {
    {
        let mut state = shared.lock().unwrap();
        if state.restarting_adb {
            return;
        }
        state.restarting_adb = true;
        state.local_network_blocked = false;
        state.log("Restarting ADB server…");
    }
    ctx.request_repaint();

    thread::spawn(move || {
        let _done = OnDrop(Some({
            let shared = shared.clone();
            let ctx = ctx.clone();
            move || {
                shared
                    .lock()
                    .unwrap_or_else(std::sync::PoisonError::into_inner)
                    .restarting_adb = false;
                ctx.request_repaint();
            }
        }));

        {
            let mut guard = AUTO_CONNECT_COOLDOWN.lock().unwrap();
            if let Some(map) = guard.as_mut() {
                map.clear();
            }
        }

        let result = {
            let _adb_work = ADB_WORK_LOCK.lock().unwrap();
            Adb::resolve(None).and_then(|adb| {
                let _ = adb.reset_server();
                #[cfg(unix)]
                {
                    let _ = Command::new("pkill")
                        .args(["-f", "adb .*fork-server"])
                        .stdin(Stdio::null())
                        .stdout(Stdio::null())
                        .stderr(Stdio::null())
                        .status();
                }
                thread::sleep(Duration::from_millis(250));
                adb.start_server()
            })
        };

        {
            let mut state = shared.lock().unwrap();
            match result {
                Ok(_) => state.log("Restarted ADB server"),
                Err(error) => state.log(format!("ADB restart failed: {error:#}")),
            }
        }
        ctx.request_repaint();
        refresh_status(shared, ctx);
    });
}

fn tracked_mirror_pids(state: &Shared) -> Vec<u32> {
    let mut pids: Vec<u32> = state.mirrors.values().map(Child::id).collect();
    if let Some(pair) = &state.pair {
        pids.push(pair.child.id());
    }
    pids
}

/// Parses `(pid, device_ids)` from Twin Mirror's `ok {"devices":[...],"pid":123,...}` reply.
fn parse_mirror_info_reply(reply: &str) -> Option<(u32, Vec<String>)> {
    let json = reply.trim().strip_prefix("ok ")?;
    let pid = json
        .split("\"pid\":")
        .nth(1)?
        .chars()
        .take_while(|c| c.is_ascii_digit())
        .collect::<String>()
        .parse::<u32>()
        .ok()?;
    let mut ids = Vec::new();
    let mut rest = json;
    while let Some((_, after)) = rest.split_once("\"id\":\"") {
        if let Some((id, tail)) = after.split_once('"') {
            ids.push(id.to_string());
            rest = tail;
        } else {
            break;
        }
    }
    Some((pid, ids))
}

/// Closes any untracked Twin Mirror windows (e.g., started from CLI or a previous
/// session) already mirroring one of `target_ids`, preventing duplicate windows.
fn close_untracked_mirrors_for(target_ids: &[&str], tracked_pids: &[u32]) {
    #[cfg(unix)]
    {
        use std::io::Write;
        use std::os::unix::net::UnixStream;

        let Some(home) = std::env::var_os("HOME") else {
            return;
        };
        let folder = std::path::PathBuf::from(home).join(".local/state/twin");
        let Ok(entries) = std::fs::read_dir(&folder) else {
            return;
        };
        let target_keys: HashSet<String> = target_ids
            .iter()
            .map(|id| hardware_serial_key(id))
            .collect();
        let mut closed_pids = Vec::new();

        for entry in entries.flatten() {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            if !(name.starts_with("capture-") && name.ends_with(".sock")) {
                continue;
            }
            let path = entry.path();
            let Ok(mut stream) = UnixStream::connect(&path) else {
                continue;
            };
            let _ = stream.set_read_timeout(Some(Duration::from_millis(800)));
            let _ = stream.set_write_timeout(Some(Duration::from_millis(800)));
            if stream.write_all(b"info\n").is_err() {
                continue;
            }
            let mut reply = String::new();
            if BufReader::new(stream).read_line(&mut reply).is_err() {
                continue;
            }
            let Some((pid, ids)) = parse_mirror_info_reply(&reply) else {
                continue;
            };
            if tracked_pids.contains(&pid) {
                continue;
            }
            let overlaps = ids.iter().any(|id| {
                target_ids.contains(&id.as_str()) || target_keys.contains(&hardware_serial_key(id))
            });
            if overlaps {
                let _ = Command::new("kill")
                    .args(["-TERM", &pid.to_string()])
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .status();
                closed_pids.push(pid);
            }
        }

        if !closed_pids.is_empty() {
            let deadline = Instant::now() + Duration::from_millis(800);
            while Instant::now() < deadline {
                let any_alive = closed_pids.iter().any(|pid| {
                    Command::new("kill")
                        .args(["-0", &pid.to_string()])
                        .stdin(Stdio::null())
                        .stdout(Stdio::null())
                        .stderr(Stdio::null())
                        .status()
                        .is_ok_and(|s| s.success())
                });
                if !any_alive {
                    break;
                }
                thread::sleep(Duration::from_millis(40));
            }
        }
    }
    #[cfg(not(unix))]
    {
        let _ = (target_ids, tracked_pids);
    }
}

/// Starts mirroring an Android device.
pub fn start_mirror(
    shared: Arc<Mutex<Shared>>,
    ctx: Context,
    device: DeviceInfo,
    mut options: twin_core::scrcpy::ScrcpyOptions,
    pair_options: PairOptions,
    watch_title: &str,
    watch_height: u32,
) {
    let pair_options = effective_mirror_options(&device, pair_options, watch_title, watch_height);
    options.window_title = pair_options.android_title.clone();
    let mirror_key = device.mirror_key.clone();
    if !begin_mirror_start(&shared, &ctx, &mirror_key, &device.name) {
        return;
    }

    thread::spawn(move || {
        let _spawn = MIRROR_SPAWN_LOCK
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let tracked_pids = {
            let state = shared.lock().unwrap();
            if !state.starting_mirrors.contains(&mirror_key) {
                return;
            }
            tracked_mirror_pids(&state)
        };
        close_untracked_mirrors_for(&[device.serial.as_str()], &tracked_pids);
        // Twin Mirror's own scrcpy client when Twin.app is installed; a
        // scrcpy on PATH otherwise (a dev build)
        let result = match Dmb::resolve() {
            Ok(dmb) => dmb
                .spawn_android(&device.serial, &pair_options)
                .map(|child| (child, Vec::new())),
            Err(_) => {
                let _adb_work = ADB_WORK_LOCK.lock().unwrap();
                Adb::resolve(None).and_then(|adb| {
                    Scrcpy::resolve_with_adb(None, false, Some(adb)).and_then(|scrcpy| {
                        let diagnostics = scrcpy.diagnostics(&options);
                        scrcpy
                            .spawn_piped(&device.serial, &options)
                            .map(|child| (child, diagnostics.warnings))
                    })
                })
            }
        };
        finish_mirror_start(&shared, &ctx, mirror_key, &device.name, result);
    });
}

/// Marks a mirror as starting; false when it already runs or starts
fn begin_mirror_start(
    shared: &Arc<Mutex<Shared>>,
    ctx: &Context,
    mirror_key: &str,
    name: &str,
) -> bool {
    let mut state = shared.lock().unwrap();
    // A mirror closed in the last seconds is still listed until reaped
    state.reap_finished_mirrors();
    let started = !state.mirrors.contains_key(mirror_key)
        && state.starting_mirrors.insert(mirror_key.to_string());
    if !started {
        state.log(format!("Already mirroring {name}"));
    }
    drop(state);
    ctx.request_repaint();
    started
}

/// Tracks a mirror spawned off the UI thread, or ends it cleanly when its
/// start was cancelled meanwhile (e.g. promoted into Side by side).
fn finish_mirror_start(
    shared: &Arc<Mutex<Shared>>,
    ctx: &Context,
    mirror_key: String,
    name: &str,
    result: anyhow::Result<(Child, Vec<String>)>,
) {
    let mut cancelled_child = None;
    let mut state = shared.lock().unwrap();
    let start_still_wanted = state.starting_mirrors.remove(&mirror_key);
    match result {
        Ok((child, _)) if !start_still_wanted => {
            cancelled_child = Some(child);
            state.log(format!("Cancelled mirror start for {name}"));
        }
        Ok((child, _)) if state.mirrors.contains_key(&mirror_key) => {
            // Another start won the race (e.g. a rapid double-click). Drop-
            // ping a Child does not kill its process, so stop this extra one
            // rather than replacing — and losing track of — the tracked one.
            end_child(child);
            state.log(format!("Already mirroring {name}"));
        }
        Ok((mut child, warnings)) => {
            state.log_tool_warnings(&warnings);
            state.log(format!("Mirroring {name} (pid {})", child.id()));

            if let Some(out) = child.stdout.take() {
                spawn_log_pump(shared.clone(), ctx.clone(), Box::new(BufReader::new(out)));
            }
            if let Some(err) = child.stderr.take() {
                spawn_log_pump(shared.clone(), ctx.clone(), Box::new(BufReader::new(err)));
            }

            state.mirrors.insert(mirror_key, child);
        }
        Err(error) if start_still_wanted => state.log(format!("Mirror failed: {error:#}")),
        Err(_) => {}
    }
    drop(state);
    // Wait for a cancelled solo mirror to release its phone stream cleanly
    // before dropping MIRROR_SPAWN_LOCK, so a waiting Side by side launch
    // never races it.
    if let Some(child) = cancelled_child {
        stop_children_gracefully(vec![child]);
    }
    ctx.request_repaint();
}

/// The key an iPhone's mirror is tracked under in `Shared::mirrors`.
pub fn iphone_mirror_key(iphone: &Iphone) -> String {
    format!("ios:{}", iphone.udid)
}

pub fn start_iphone_mirror(
    shared: Arc<Mutex<Shared>>,
    ctx: Context,
    iphone: Iphone,
    height: u32,
    title: &str,
    touch_pointer: bool,
    on_top: bool,
) {
    let mirror_key = iphone_mirror_key(&iphone);
    if !begin_mirror_start(&shared, &ctx, &mirror_key, &iphone.name) {
        return;
    }
    let title = crate::config::resolved_title(title, &iphone.name);
    // Starting Twin Mirror runs dmb, off the UI thread
    thread::spawn(move || {
        let _spawn = MIRROR_SPAWN_LOCK
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let tracked_pids = {
            let state = shared.lock().unwrap();
            if !state.starting_mirrors.contains(&mirror_key) {
                return;
            }
            tracked_mirror_pids(&state)
        };
        close_untracked_mirrors_for(&[iphone.udid.as_str()], &tracked_pids);
        let result = Dmb::resolve()
            .and_then(|dmb| dmb.spawn_mirror(&iphone.udid, height, &title, touch_pointer, on_top))
            .map(|child| (child, Vec::new()));
        finish_mirror_start(&shared, &ctx, mirror_key, &iphone.name, result);
    });
}

/// Marks Side by side as starting and pulls out any solo mirrors of these two
/// phones so they can close cleanly before the paired window connects.
fn begin_pair_start(state: &mut Shared, keys: [String; 2]) -> Option<(u64, Vec<Child>)> {
    state.reap_finished_mirrors();
    if state.pair.is_some() || state.starting_pair.is_some() {
        state.log("Side by side is already open");
        return None;
    }
    let mut replaced = Vec::new();
    for key in &keys {
        state.starting_mirrors.remove(key);
        if let Some(child) = state.mirrors.remove(key) {
            replaced.push(child);
        }
    }
    state.next_pair_start_id += 1;
    let id = state.next_pair_start_id;
    state.starting_pair = Some(StartingPair { id, keys });
    Some((id, replaced))
}

fn pair_start_still_wanted(state: &Shared, start_id: u64) -> bool {
    state
        .starting_pair
        .as_ref()
        .is_some_and(|pair| pair.id == start_id)
}

/// Opens side by side for this Android phone and this iPhone.
pub fn start_pair(
    shared: Arc<Mutex<Shared>>,
    ctx: Context,
    device: DeviceInfo,
    iphone: Iphone,
    mut options: PairOptions,
) {
    options.android_title = crate::config::resolved_title(&options.android_title, &device.name);
    options.iphone_title = crate::config::resolved_title(&options.iphone_title, &iphone.name);
    let keys = [device.mirror_key.clone(), iphone_mirror_key(&iphone)];
    let pair_id = iphone.udid.clone();
    let label = format!("{} and {}", device.name, iphone.name);
    let target_ids = vec![device.serial.clone(), iphone.udid.clone()];
    spawn_pair_window(shared, ctx, keys, pair_id, label, target_ids, move |dmb| {
        dmb.spawn_pair(&device.serial, &iphone.udid, &options)
    });
}

/// Opens side by side for an Android phone and a Wear OS watch.
pub fn start_watch_pair(
    shared: Arc<Mutex<Shared>>,
    ctx: Context,
    phone: DeviceInfo,
    watch: DeviceInfo,
    mut options: PairOptions,
) {
    options.android_title = crate::config::resolved_title(&options.android_title, &phone.name);
    options.iphone_title = crate::config::resolved_title(&options.iphone_title, &watch.name);
    options.second_round = watch.is_watch;
    let keys = [phone.mirror_key.clone(), watch.mirror_key.clone()];
    let pair_id = watch.serial.clone();
    let label = format!("{} and {}", phone.name, watch.name);
    let target_ids = vec![phone.serial.clone(), watch.serial.clone()];
    spawn_pair_window(shared, ctx, keys, pair_id, label, target_ids, move |dmb| {
        dmb.spawn_android_pair(&phone.serial, &watch.serial, &options)
    });
}

fn spawn_pair_window(
    shared: Arc<Mutex<Shared>>,
    ctx: Context,
    keys: [String; 2],
    pair_id: String,
    label: String,
    target_ids: Vec<String>,
    spawn: impl FnOnce(Dmb) -> anyhow::Result<Child> + Send + 'static,
) {
    let Some((start_id, replaced)) = begin_pair_start(&mut shared.lock().unwrap(), keys.clone())
    else {
        return;
    };
    ctx.request_repaint();

    thread::spawn(move || {
        let _spawn = MIRROR_SPAWN_LOCK
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        stop_children_gracefully(replaced);
        // Stop both (or a stop + restart) while replaced solo windows closed cancels this start
        let tracked_pids = {
            let state = shared.lock().unwrap();
            if !pair_start_still_wanted(&state, start_id) {
                return;
            }
            tracked_mirror_pids(&state)
        };
        let target_refs: Vec<&str> = target_ids.iter().map(String::as_str).collect();
        close_untracked_mirrors_for(&target_refs, &tracked_pids);
        let result = Dmb::resolve().and_then(spawn);
        let mut state = shared.lock().unwrap();
        // Stop both, pressed while it opened, cleared the start
        let wanted = pair_start_still_wanted(&state, start_id);
        if wanted {
            state.starting_pair = None;
        }
        match result {
            Ok(child) if !wanted || state.pair.is_some() => {
                end_child(child);
                state.log("Cancelled side by side");
            }
            Ok(mut child) => {
                state.log(format!("Showing {label} side by side (pid {})", child.id()));
                if let Some(out) = child.stdout.take() {
                    spawn_log_pump(shared.clone(), ctx.clone(), Box::new(BufReader::new(out)));
                }
                if let Some(err) = child.stderr.take() {
                    spawn_log_pump(shared.clone(), ctx.clone(), Box::new(BufReader::new(err)));
                }
                state.pair = Some(PairMirror {
                    keys,
                    shown: [true, true],
                    pair_id,
                    child,
                });
            }
            Err(error) if wanted => state.log(format!("Side by side failed: {error:#}")),
            Err(_) => {}
        }
        drop(state);
        ctx.request_repaint();
    });
}

pub fn stop_pair(shared: &Arc<Mutex<Shared>>) {
    let mut state = shared.lock().unwrap();
    if state.starting_pair.take().is_some() {
        state.log("Cancelled side by side");
    }
    if let Some(pair) = state.pair.take() {
        end_child(pair.child);
        state.log("Closed side by side");
    }
}

/// Serialises telling Twin Mirror which panes to show
static PANE_LOCK: Mutex<()> = Mutex::new(());

/// Shows or hides one phone of the open pair: 0 the Android phone, 1 the
/// iPhone. Hiding the last one shown closes the pair.
pub fn set_pair_pane(shared: &Arc<Mutex<Shared>>, ctx: &Context, index: usize, visible: bool) {
    let mut state = shared.lock().unwrap();
    let Some(pair) = state.pair.as_mut() else {
        return;
    };
    let mut shown = pair.shown;
    shown[index] = visible;
    if !shown.contains(&true) {
        drop(state);
        stop_pair(shared);
        return;
    }
    let pair_id = pair.pair_id.clone();
    // Shown at once; Twin Mirror is told off the UI thread, so a mirror
    // that hangs can't freeze the popover, and a failure puts it back
    pair.shown[index] = visible;
    drop(state);
    let pane = if index == 0 { "android" } else { "iphone" };
    let shared = shared.clone();
    let ctx = ctx.clone();
    thread::spawn(move || {
        // One at a time, each sending the pane as it is when its turn comes,
        // so quick toggles can't reach Twin Mirror out of order
        let _pane = PANE_LOCK
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let Some(sent) = shared
            .lock()
            .unwrap()
            .pair
            .as_ref()
            .filter(|pair| pair.pair_id == pair_id)
            .map(|pair| pair.shown[index])
        else {
            return;
        };
        if let Err(error) = Dmb::resolve().and_then(|dmb| dmb.set_pane(&pair_id, pane, sent)) {
            let mut state = shared.lock().unwrap();
            roll_back_pane(&mut state, &pair_id, index, sent);
            state.log(format!("Twin pane failed: {error:#}"));
            drop(state);
            ctx.request_repaint();
        }
    });
}

/// Puts one pane back after Twin Mirror refused `sent`, unless a later
/// toggle changed it since; the other pane is left as it is
fn roll_back_pane(state: &mut Shared, pair_id: &str, index: usize, sent: bool) {
    if let Some(pair) = state.pair.as_mut().filter(|pair| pair.pair_id == pair_id)
        && pair.shown[index] == sent
    {
        pair.shown[index] = !sent;
    }
}

pub fn start_avd(shared: Arc<Mutex<Shared>>, ctx: Context, name: String) {
    {
        let mut state = shared.lock().unwrap();
        // Starting one still shutting down would race its shutdown
        if state.deleting_avds.contains(&name) || state.stopping.contains_key(&name) {
            return;
        }
        if state.snapshot.as_ref().is_some_and(|snapshot| {
            snapshot
                .avds
                .iter()
                .any(|avd| avd.name == name && !avd.can_launch(false))
        }) {
            state.log(format!("AVD {name} is already running"));
            return;
        }
        if !state.starting_avds.insert(name.clone()) {
            state.log(format!("Already starting AVD {name}"));
            drop(state);
            ctx.request_repaint();
            return;
        }
    }

    thread::spawn(move || {
        match Emulator::resolve(None).and_then(|emulator| emulator.launch(&name)) {
            Ok(mut child) => {
                {
                    let mut state = shared.lock().unwrap();
                    state.log(format!("Starting AVD {name} (pid {})", child.id()));
                    if let Some(err) = child.stderr.take() {
                        spawn_log_pump(shared.clone(), ctx.clone(), Box::new(BufReader::new(err)));
                    }
                }
                ctx.request_repaint();
                refresh_status(shared.clone(), ctx.clone());

                // This thread logs the emulator's output until it exits;
                // the refresh that lists it ends its "Starting…"
                if let Some(out) = child.stdout.take() {
                    pump_log(&shared, &ctx, BufReader::new(out));
                }
                let status = child.wait();
                let mut state = shared.lock().unwrap();
                // One that crashed before adb listed it
                state.starting_avds.remove(&name);
                match status {
                    Ok(status) if !status.success() => {
                        state.log(format!("AVD {name} exited with status {status}"));
                    }
                    Err(error) => state.log(format!("Could not wait for AVD {name}: {error}")),
                    _ => {}
                }
                drop(state);
                ctx.request_repaint();
                refresh_status(shared, ctx);
            }
            Err(error) => {
                let mut state = shared.lock().unwrap();
                state.starting_avds.remove(&name);
                state.log(format!("Could not start AVD {name}: {error:#}"));
                drop(state);
                ctx.request_repaint();
            }
        }
    });
}

pub fn delete_avd(shared: Arc<Mutex<Shared>>, ctx: Context, name: String) {
    {
        let mut state = shared.lock().unwrap();
        let stopped = state.snapshot.as_ref().is_some_and(|snapshot| {
            snapshot
                .avds
                .iter()
                .any(|avd| avd.name == name && avd.device.is_none())
        });
        if !stopped
            || state.starting_avds.contains(&name)
            || !state.deleting_avds.insert(name.clone())
        {
            return;
        }
    }
    ctx.request_repaint();

    thread::spawn(move || {
        let result = (|| -> anyhow::Result<()> {
            let _adb_work = ADB_WORK_LOCK.lock().unwrap();
            let adb = Adb::resolve(None)?;
            let devices = adb.devices()?;
            // A stale emulator entry that no longer answers cannot be running
            // this AVD, so a failed lookup is skipped rather than blocking.
            let active_names: Vec<_> = devices
                .iter()
                .filter(|device| is_emulator(device))
                .filter_map(|device| adb.emulator_avd_name(&device.serial).ok())
                .collect();
            anyhow::ensure!(
                !active_names.contains(&name),
                "AVD {name} is running; stop it before deleting"
            );
            emulator::remove_avd(&name)
        })();

        let mut state = shared.lock().unwrap();
        state.deleting_avds.remove(&name);
        match result {
            Ok(()) => {
                if let Some(snapshot) = &mut state.snapshot {
                    snapshot.avds.retain(|avd| avd.name != name);
                }
                state.avd_generation += 1;
                state.log(format!("Deleted AVD {name}"));
            }
            Err(error) => state.log(format!("Could not delete AVD {name}: {error:#}")),
        }
        drop(state);
        ctx.request_repaint();
        refresh_status(shared, ctx);
    });
}

fn spawn_log_pump(shared: Arc<Mutex<Shared>>, ctx: Context, reader: Box<dyn BufRead + Send>) {
    thread::spawn(move || pump_log(&shared, &ctx, reader));
}

/// Logs each line `reader` gives until it ends
fn pump_log(shared: &Arc<Mutex<Shared>>, ctx: &Context, reader: impl BufRead) {
    for line in reader.lines().map_while(Result::ok) {
        if line.trim().is_empty() {
            continue;
        }

        shared.lock().unwrap().log(line);
        ctx.request_repaint();
    }
}

pub fn stop_mirror(shared: &Arc<Mutex<Shared>>, serial: &str) {
    let mut state = shared.lock().unwrap();

    if let Some(child) = state.mirrors.remove(serial) {
        end_child(child);
        state.log(format!("Stopped mirror of {serial}"));
    } else if state.starting_mirrors.remove(serial) {
        state.log(format!("Cancelled mirror start for {serial}"));
    }
}

pub fn stop_all_mirrors(shared: &Arc<Mutex<Shared>>) {
    let mut state = shared.lock().unwrap();
    for (_, child) in state.mirrors.drain() {
        end_child(child);
    }
    if let Some(pair) = state.pair.take() {
        end_child(pair.child);
    }
    state.starting_pair = None;
    state.starting_mirrors.clear();
}

pub fn start_pairing(shared: Arc<Mutex<Shared>>, ctx: Context) {
    let cancel = Arc::new(AtomicBool::new(false));

    {
        let mut state = shared.lock().unwrap();

        if let Some(session) = &state.pairing {
            session.cancel.store(true, Ordering::Relaxed);
        }

        state.pairing = Some(PairingSession {
            phase: PairingPhase::Connecting {
                progress: PairingProgress::new(
                    PairingProgressKind::WaitingForQrScan,
                    "Preparing QR",
                    "Generating a new ADB pairing QR code.",
                ),
            },
            cancel: cancel.clone(),
        });
        state.log("Pairing started");
        drop(state);

        let shared = shared.clone();
        let ctx = ctx.clone();
        thread::spawn(move || {
            // The Wi-Fi check runs several macOS tools; off the UI thread,
            // with Shared unlocked
            if mock::pairing().is_none()
                && let Err(error) = wifi::ensure_pairing_wifi_ready()
            {
                let message = format!("{error:#}");
                let mut state = shared.lock().unwrap();
                if !cancel.load(Ordering::Relaxed) {
                    state.pairing = Some(PairingSession {
                        phase: PairingPhase::Failed {
                            message: message.clone(),
                        },
                        cancel,
                    });
                    state.log(format!("Pairing blocked: {message}"));
                }
                drop(state);
                ctx.request_repaint();
                return;
            }
            pairing_worker(shared, ctx, cancel)
        });
    }

    ctx.request_repaint();
}

/// Polls `_adb-tls-pairing._tcp` via ADB mDNS and macOS Bonjour while the
/// Pairing code form is open so a watch's or phone's IP:port fills in automatically.
pub fn start_pairing_discovery(shared: Arc<Mutex<Shared>>, ctx: Context) {
    let cancel = Arc::new(AtomicBool::new(false));
    {
        let mut state = shared.lock().unwrap();
        if state.pairing_discovering {
            return;
        }
        if let Some(old) = state.pairing_discovery_cancel.take() {
            old.store(true, Ordering::Relaxed);
        }
        state.pairing_discovering = true;
        state.pairing_discovery_cancel = Some(cancel.clone());
    }
    ctx.request_repaint();

    thread::spawn(move || {
        while !cancel.load(Ordering::Relaxed) {
            let candidates = if mock::pairing().is_some() {
                Vec::new()
            } else {
                // Hold ADB_WORK_LOCK only around the fast `adb mdns services`
                // call, never across the Bonjour lookup or the sleep.
                let services = {
                    let _adb_work = ADB_WORK_LOCK.lock().unwrap();
                    Adb::resolve(None)
                        .and_then(|adb| adb.mdns_services())
                        .map_err(|error| format!("{error:#}"))
                };
                if cancel.load(Ordering::Relaxed) {
                    break;
                }
                pairing::discover_all_pairing_candidates(
                    services.as_deref().map_err(Clone::clone),
                    Duration::from_millis(1200),
                )
            };

            if cancel.load(Ordering::Relaxed) {
                break;
            }

            let mut state = shared.lock().unwrap();
            let owned = state
                .pairing_discovery_cancel
                .as_ref()
                .is_some_and(|active| Arc::ptr_eq(active, &cancel));
            if !owned {
                break;
            }
            let changed = state.pairing_candidates != candidates;
            state.pairing_candidates = candidates;
            drop(state);
            if changed {
                ctx.request_repaint();
            }

            if sleep_or_cancel(&cancel, Duration::from_millis(1500)).is_err() {
                break;
            }
        }
    });
}

pub fn stop_pairing_discovery(shared: &Arc<Mutex<Shared>>) {
    let mut state = shared.lock().unwrap();
    state.pairing_discovering = false;
    if let Some(cancel) = state.pairing_discovery_cancel.take() {
        cancel.store(true, Ordering::Relaxed);
    }
    state.pairing_candidates.clear();
}

/// Pairs an Android phone or Wear OS watch with its Wireless debugging IP:port
/// and 6-digit pairing code.
pub fn start_code_pairing(
    shared: Arc<Mutex<Shared>>,
    ctx: Context,
    endpoint: String,
    code: String,
) {
    stop_pairing_discovery(&shared);
    let cancel = Arc::new(AtomicBool::new(false));
    {
        let mut state = shared.lock().unwrap();
        if let Some(session) = &state.pairing {
            session.cancel.store(true, Ordering::Relaxed);
        }
        state.pairing = Some(PairingSession {
            phase: PairingPhase::Connecting {
                progress: PairingProgress::new(
                    PairingProgressKind::CompletingPairing,
                    "Pairing with code",
                    format!("Pairing with {endpoint}…"),
                )
                .endpoint(endpoint.clone()),
            },
            cancel: cancel.clone(),
        });
        state.log(format!("Code pairing started for {endpoint}"));
    }
    ctx.request_repaint();

    thread::spawn(move || {
        let result = match mock::pairing() {
            Some(mock) => run_mock_code_pairing(&shared, &ctx, &cancel, mock),
            None => run_code_pairing(&shared, &ctx, &cancel, &endpoint, &code),
        };
        finish_pairing(shared, ctx, cancel, result);
    });
}

/// Cancels a pairing whose QR code no one has scanned yet, as the popover
/// hides: its wait would otherwise run on unseen for two minutes
pub fn cancel_unscanned_pairing(shared: &Arc<Mutex<Shared>>) {
    stop_pairing_discovery(shared);
    let unscanned = shared
        .lock()
        .unwrap()
        .pairing
        .as_ref()
        .is_some_and(|session| pairing_unscanned(&session.phase));
    if unscanned {
        cancel_pairing(shared);
    }
}

/// Making or showing a QR code, before a phone scanned it
fn pairing_unscanned(phase: &PairingPhase) -> bool {
    match phase {
        PairingPhase::Qr { .. } => true,
        PairingPhase::Connecting { progress } => {
            progress.kind == PairingProgressKind::WaitingForQrScan
        }
        PairingPhase::Failed { .. } | PairingPhase::Paired { .. } => false,
    }
}

pub fn cancel_pairing(shared: &Arc<Mutex<Shared>>) {
    stop_pairing_discovery(shared);
    let mut state = shared.lock().unwrap();

    if let Some(session) = state.pairing.take() {
        session.cancel.store(true, Ordering::Relaxed);
        if !matches!(session.phase, PairingPhase::Paired { .. }) {
            state.log("Pairing cancelled");
        }
    }
}

fn pairing_worker(shared: Arc<Mutex<Shared>>, ctx: Context, cancel: Arc<AtomicBool>) {
    let result = match mock::pairing() {
        Some(mock) => run_mock_pairing(&shared, &ctx, &cancel, mock),
        None => run_pairing(&shared, &ctx, &cancel),
    };
    finish_pairing(shared, ctx, cancel, result);
}

fn finish_pairing(
    shared: Arc<Mutex<Shared>>,
    ctx: Context,
    cancel: Arc<AtomicBool>,
    result: anyhow::Result<String>,
) {
    if cancel.load(Ordering::Relaxed) {
        return;
    }

    let mut state = shared.lock().unwrap();
    if !pairing_session_owns_cancel(&state, &cancel) {
        return;
    }

    match result {
        Ok(device_name) => {
            state.log(format!("Paired and connected to {device_name}"));
            set_phase(
                &mut state,
                PairingPhase::Paired {
                    device_name,
                    at: Instant::now(),
                },
            );
            drop(state);
            refresh_status(shared, ctx.clone());
        }
        Err(error) => {
            state.log(format!("Pairing failed: {error:#}"));
            set_phase(
                &mut state,
                PairingPhase::Failed {
                    message: format!("{error:#}"),
                },
            );
        }
    }
    ctx.request_repaint();
}

fn pairing_session_owns_cancel(state: &Shared, cancel: &Arc<AtomicBool>) -> bool {
    state
        .pairing
        .as_ref()
        .is_some_and(|session| Arc::ptr_eq(&session.cancel, cancel))
}

fn set_phase(state: &mut Shared, phase: PairingPhase) {
    if let Some(session) = &mut state.pairing {
        session.phase = phase;
    }
}

fn run_pairing(
    shared: &Arc<Mutex<Shared>>,
    ctx: &Context,
    cancel: &Arc<AtomicBool>,
) -> anyhow::Result<String> {
    let mut delegate = AppPairingDelegate {
        shared,
        ctx,
        cancel,
        adb_work: Some(ADB_WORK_LOCK.lock().unwrap()),
    };
    let adb = Adb::resolve(None)?;
    let phone = pairing_flow::pair_and_connect(&adb, PAIRING_TIMEOUT, &mut delegate)?;

    Ok(phone.display_name)
}

fn run_code_pairing(
    shared: &Arc<Mutex<Shared>>,
    ctx: &Context,
    cancel: &Arc<AtomicBool>,
    endpoint: &str,
    code: &str,
) -> anyhow::Result<String> {
    let mut delegate = AppPairingDelegate {
        shared,
        ctx,
        cancel,
        adb_work: Some(ADB_WORK_LOCK.lock().unwrap()),
    };
    let adb = Adb::resolve(None)?;
    let device = pairing_flow::pair_with_code_and_connect(
        &adb,
        endpoint,
        code,
        PAIRING_TIMEOUT,
        &mut delegate,
    )?;

    Ok(device.display_name)
}

fn run_mock_code_pairing(
    shared: &Arc<Mutex<Shared>>,
    ctx: &Context,
    cancel: &Arc<AtomicBool>,
    mock: mock::MockPairing,
) -> anyhow::Result<String> {
    let mut delegate = AppPairingDelegate {
        shared,
        ctx,
        cancel,
        adb_work: None,
    };
    let steps = [
        (
            PairingProgressKind::CompletingPairing,
            "Pairing",
            "Completing pairing with the 6-digit code.",
        ),
        (
            PairingProgressKind::Connecting,
            "Connecting",
            "Opening a wireless debugging connection.",
        ),
        (
            PairingProgressKind::Verifying,
            "Verifying",
            "Checking that the device answers over adb.",
        ),
    ];
    for (kind, title, detail) in steps {
        delegate.on_event(PairingEvent::Progress(
            PairingProgress::new(kind, title, detail).endpoint(mock::PHONE_ENDPOINT),
        ))?;
        delegate.sleep(Duration::from_millis(600))?;
    }
    match mock.outcome {
        mock::Outcome::Failure => {
            anyhow::bail!("Mock pairing failed: the device rejected the pairing code.")
        }
        mock::Outcome::Success => {
            let mut state = shared.lock().unwrap();
            if !state
                .mock_devices
                .iter()
                .any(|device| device.serial == mock::PHONE_ENDPOINT)
            {
                state.mock_devices.push(DeviceInfo {
                    serial: mock::PHONE_ENDPOINT.to_string(),
                    mirror_key: mock::PHONE_ENDPOINT.to_string(),
                    name: "Pixel Watch 3".to_string(),
                    ready: true,
                    state: "device".to_string(),
                    is_emulator: false,
                    is_watch: true,
                    android_version: "15".to_string(),
                    wireless: true,
                });
            }
            Ok("Pixel Watch 3".to_string())
        }
    }
}

/// Feeds the app's pairing delegate a scripted pairing: the same events a real
/// pairing produces, with a simulated scan instead of mDNS and adb.
fn run_mock_pairing(
    shared: &Arc<Mutex<Shared>>,
    ctx: &Context,
    cancel: &Arc<AtomicBool>,
    mock: mock::MockPairing,
) -> anyhow::Result<String> {
    let mut delegate = AppPairingDelegate {
        shared,
        ctx,
        cancel,
        adb_work: None,
    };
    delegate.on_event(PairingEvent::QrReady(PairingQr::with_instance(
        "twin-mock".to_string(),
    )))?;
    delegate.sleep(mock.scan_after)?;

    let steps = [
        (
            PairingProgressKind::CompletingPairing,
            "Pairing",
            "The phone scanned the code; completing pairing.",
        ),
        (
            PairingProgressKind::Connecting,
            "Connecting",
            "Opening a wireless debugging connection.",
        ),
        (
            PairingProgressKind::Verifying,
            "Verifying",
            "Checking that the phone answers over adb.",
        ),
    ];
    for (kind, title, detail) in steps {
        delegate.on_event(PairingEvent::Progress(
            PairingProgress::new(kind, title, detail).endpoint(mock::PHONE_ENDPOINT),
        ))?;
        delegate.sleep(Duration::from_millis(900))?;
    }

    match mock.outcome {
        mock::Outcome::Failure => {
            anyhow::bail!("Mock pairing failed: the phone rejected the pairing code.")
        }
        mock::Outcome::Success => {
            let mut state = shared.lock().unwrap();
            if !state
                .mock_devices
                .iter()
                .any(|device| device.serial == mock::PHONE_ENDPOINT)
            {
                state.mock_devices.push(DeviceInfo {
                    serial: mock::PHONE_ENDPOINT.to_string(),
                    mirror_key: mock::PHONE_ENDPOINT.to_string(),
                    name: mock::PHONE_NAME.to_string(),
                    ready: true,
                    state: "device".to_string(),
                    is_emulator: false,
                    is_watch: false,
                    android_version: "16".to_string(),
                    wireless: true,
                });
            }
            Ok(mock::PHONE_NAME.to_string())
        }
    }
}

struct AppPairingDelegate<'a> {
    shared: &'a Arc<Mutex<Shared>>,
    ctx: &'a Context,
    cancel: &'a Arc<AtomicBool>,
    /// Held while the pairing flow runs adb, let go while it waits between
    /// polls (most of a 120 s QR wait), so other adb work gets its turn
    adb_work: Option<MutexGuard<'static, ()>>,
}

impl PairingFlowDelegate for AppPairingDelegate<'_> {
    fn on_event(&mut self, event: PairingEvent) -> anyhow::Result<()> {
        ensure_not_cancelled(self.cancel)?;

        match event {
            PairingEvent::Section { title, lines } => {
                self.shared
                    .lock()
                    .unwrap()
                    .log(format!("{title}: {}", lines.join(" ")));
            }
            PairingEvent::QrReady(qr) => {
                let modules = qr.modules()?;
                update_phase(
                    self.shared,
                    self.ctx,
                    self.cancel,
                    PairingPhase::Qr {
                        modules,
                        progress: PairingProgress::new(
                            PairingProgressKind::WaitingForQrScan,
                            "Waiting for QR scan",
                            "Listening for the phone's pairing service.",
                        )
                        .deadline(Instant::now() + PAIRING_TIMEOUT),
                    },
                );
                self.shared
                    .lock()
                    .unwrap()
                    .log(format!("Pairing QR ready ({})", qr.instance));
            }
            PairingEvent::Progress(progress) => {
                if progress.kind == PairingProgressKind::WaitingForQrScan {
                    update_qr_progress(self.shared, self.ctx, self.cancel, progress);
                } else {
                    update_phase(
                        self.shared,
                        self.ctx,
                        self.cancel,
                        PairingPhase::Connecting { progress },
                    );
                }
            }
            PairingEvent::Status(message) => self.shared.lock().unwrap().log(message),
            PairingEvent::Success(message) => self.shared.lock().unwrap().log(message),
            PairingEvent::Warning(message) => self
                .shared
                .lock()
                .unwrap()
                .log(format!("Warning: {message}")),
        }

        Ok(())
    }

    fn sleep(&mut self, duration: Duration) -> anyhow::Result<()> {
        let held = self.adb_work.take().is_some();
        sleep_or_cancel(self.cancel, duration)?;
        if held {
            self.adb_work = Some(ADB_WORK_LOCK.lock().unwrap());
        }
        Ok(())
    }

    fn choose_already_connected(
        &mut self,
        _phones: &[pairing_flow::ConnectedPhone],
    ) -> anyhow::Result<AlreadyConnectedChoice> {
        Ok(AlreadyConnectedChoice::KeepWaiting)
    }

    fn manual_connect_endpoint(&mut self) -> anyhow::Result<Option<String>> {
        self.shared.lock().unwrap().log(
            "Automatic connection discovery timed out; manual endpoint entry is only available in the CLI.",
        );
        Ok(None)
    }
}

fn update_phase(
    shared: &Arc<Mutex<Shared>>,
    ctx: &Context,
    cancel: &Arc<AtomicBool>,
    phase: PairingPhase,
) {
    let mut state = shared.lock().unwrap();
    if !pairing_session_owns_cancel(&state, cancel) {
        return;
    }

    set_phase(&mut state, phase);
    drop(state);
    ctx.request_repaint();
}

fn update_qr_progress(
    shared: &Arc<Mutex<Shared>>,
    ctx: &Context,
    cancel: &Arc<AtomicBool>,
    progress: PairingProgress,
) {
    let mut state = shared.lock().unwrap();
    if !pairing_session_owns_cancel(&state, cancel) {
        return;
    }

    if let Some(PairingSession {
        phase: PairingPhase::Qr {
            progress: current, ..
        },
        ..
    }) = &mut state.pairing
    {
        *current = progress;
    }

    drop(state);
    ctx.request_repaint();
}

fn ensure_not_cancelled(cancel: &Arc<AtomicBool>) -> anyhow::Result<()> {
    if cancel.load(Ordering::Relaxed) {
        anyhow::bail!("cancelled");
    }

    Ok(())
}

fn sleep_or_cancel(cancel: &Arc<AtomicBool>, duration: Duration) -> anyhow::Result<()> {
    let deadline = Instant::now() + duration;

    while Instant::now() < deadline {
        ensure_not_cancelled(cancel)?;
        thread::sleep(
            deadline
                .saturating_duration_since(Instant::now())
                .min(Duration::from_millis(100)),
        );
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn utc_offset_parses_date_output_and_rejects_the_rest() {
        assert_eq!(parse_utc_offset("+0100\n"), Some(3600));
        assert_eq!(parse_utc_offset("-0330"), Some(-(3 * 3600 + 30 * 60)));
        // Empty output used to panic in split_at while Shared was locked
        assert_eq!(parse_utc_offset(""), None);
        assert_eq!(parse_utc_offset("\n"), None);
        assert_eq!(parse_utc_offset("+1"), None);
        assert_eq!(parse_utc_offset("é0100"), None);
    }

    #[test]
    fn deletion_rejects_running_starting_and_already_deleting_avds() {
        let tool = ToolInfo {
            available: true,
            detail: String::new(),
            warnings: vec![],
        };
        for (device, starting, deleting) in [
            (Some(device_info("emulator-5554", true, true)), false, false),
            (
                Some(device_info("emulator-5554", true, false)),
                false,
                false,
            ),
            (None, true, false),
            (None, false, true),
        ] {
            let shared = Arc::new(Mutex::new(Shared {
                snapshot: Some(Snapshot {
                    emulator: tool.clone(),
                    mirror: tool.clone(),
                    xcode: tool.clone(),
                    devices: vec![],
                    nearby_wireless: vec![],
                    adb_health: AdbHealth::default(),
                    downloads_granted: None,
                    avds: vec![AvdInfo {
                        name: "Pixel_9a".to_string(),
                        device,
                    }],
                    iphones: vec![],
                    simulators: Vec::new(),
                }),
                starting_avds: if starting {
                    HashSet::from(["Pixel_9a".to_string()])
                } else {
                    HashSet::new()
                },
                deleting_avds: if deleting {
                    HashSet::from(["Pixel_9a".to_string()])
                } else {
                    HashSet::new()
                },
                ..Default::default()
            }));
            delete_avd(shared.clone(), Context::default(), "Pixel_9a".to_string());
            assert_eq!(
                shared.lock().unwrap().deleting_avds.contains("Pixel_9a"),
                deleting
            );
            if deleting {
                start_avd(shared.clone(), Context::default(), "Pixel_9a".to_string());
                assert!(shared.lock().unwrap().starting_avds.is_empty());
            }
        }
    }

    #[test]
    fn avd_keeps_its_row_through_launch_running_and_shutdown() {
        let names = vec!["Pixel_9a".to_string(), "Pixel_10_Pro_XL".to_string()];
        let running_avds = HashMap::from([("emulator-5554".to_string(), "Pixel_9a".to_string())]);
        let phone = device_info("phone", false, true);
        let emulator = device_info("emulator-5554", true, true);

        for (devices, launching, expected_status, can_launch) in [
            (vec![phone.clone()], false, "Stopped", true),
            (vec![phone.clone()], true, "Starting…", false),
            (
                vec![phone.clone(), device_info("emulator-5554", true, false)],
                true,
                "Starting…",
                false,
            ),
            (
                vec![phone.clone(), emulator.clone()],
                true,
                "Running",
                false,
            ),
            (vec![phone.clone(), emulator], false, "Running", false),
            (vec![phone], false, "Stopped", true),
        ] {
            let rows = avd_rows(names.clone(), &devices, &running_avds);
            assert_eq!(
                rows.iter().map(|row| &row.name).collect::<Vec<_>>(),
                names.iter().collect::<Vec<_>>()
            );
            assert_eq!(status(&rows[0], launching), expected_status);
            assert_eq!(rows[0].can_launch(launching), can_launch);
            assert_eq!(status(&rows[1], false), "Stopped");
        }
    }

    #[test]
    fn external_emulators_stay_visible_without_avd_discovery() {
        let running = device_info("emulator-5554", true, true);
        let offline = device_info("emulator-5556", true, false);
        let rows = avd_rows(
            vec![],
            &[device_info("phone", false, true), running, offline],
            &HashMap::from([("emulator-5554".to_string(), "Pixel_9a".to_string())]),
        );

        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].name, "Pixel_9a");
        assert_eq!(status(&rows[0], false), "Running");
        assert_eq!(rows[1].name, "emulator-5556");
        assert_eq!(status(&rows[1], false), "offline");
        assert!(rows.iter().all(|row| !row.can_launch(false)));
    }

    #[test]
    fn multiple_instances_of_an_avd_use_one_running_row() {
        let rows = avd_rows(
            vec!["Pixel_9a".to_string()],
            &[
                device_info("emulator-5554", true, true),
                device_info("emulator-5556", true, false),
            ],
            &HashMap::from([
                ("emulator-5554".to_string(), "Pixel_9a".to_string()),
                ("emulator-5556".to_string(), "Pixel_9a".to_string()),
            ]),
        );

        assert_eq!(rows.len(), 1);
        assert_eq!(status(&rows[0], false), "Running");
        assert!(!rows[0].can_launch(false));
    }

    #[test]
    fn refreshes_asked_for_mid_run_queue_once() {
        let mut queue = RefreshQueue::default();
        assert!(queue.request(true));
        // Asked for while one runs: dropped before, now held for one rerun
        assert!(!queue.request(true));
        assert!(!queue.request(true));
        assert!(queue.finish());
        assert!(queue.request(true));
        assert!(!queue.finish());

        // A light probe adds nothing to a refresh, and a full refresh
        // waits behind a probe
        assert!(queue.request(false));
        assert!(!queue.request(false));
        assert!(!queue.finish());
        assert!(queue.request(false));
        assert!(!queue.request(true));
        assert!(queue.finish());
    }

    fn tool() -> ToolInfo {
        ToolInfo {
            available: true,
            detail: String::new(),
            warnings: vec![],
        }
    }

    fn snapshot(devices: Vec<DeviceInfo>, avds: Vec<AvdInfo>) -> Snapshot {
        Snapshot {
            emulator: tool(),
            mirror: tool(),
            xcode: tool(),
            devices,
            nearby_wireless: vec![],
            adb_health: AdbHealth::default(),
            downloads_granted: None,
            avds,
            iphones: vec![],
            simulators: vec![],
        }
    }

    fn iphone() -> Iphone {
        Iphone {
            udid: "00008150-TEST".to_string(),
            name: "iPhone".to_string(),
            model: "iPhone Air".to_string(),
            os_version: "27.0".to_string(),
        }
    }

    #[test]
    fn slow_apple_lookups_keep_newer_android_state() {
        let mut state = Shared::default();
        let avd = |device| AvdInfo {
            name: "Pixel_9a".to_string(),
            device,
        };
        // The refresh that started the lookups saw no emulator; a later one
        // saw it running and a phone
        publish_snapshot(&mut state, snapshot(vec![], vec![avd(None)]), 0);
        let emulator = device_info("emulator-5554", true, true);
        let phone = device_info("phone", false, true);
        publish_snapshot(
            &mut state,
            snapshot(vec![phone, emulator.clone()], vec![avd(Some(emulator))]),
            0,
        );
        state.stopping.insert("SIM".to_string(), Instant::now());

        merge_apple_lookups(&mut state, vec![iphone()], vec![]);

        let shown = state.snapshot.as_ref().unwrap();
        assert_eq!(shown.devices.len(), 2);
        assert!(shown.avds[0].device.is_some());
        assert_eq!(shown.iphones.len(), 1);
        // The simulator is gone, so its shutdown is done
        assert!(state.stopping.is_empty());
    }

    #[test]
    fn menu_icon_counts_iphones() {
        let mut only_iphone = snapshot(vec![device_info("phone", false, false)], vec![]);
        assert!(!snapshot_connected(&only_iphone));
        only_iphone.iphones.push(iphone());
        assert!(snapshot_connected(&only_iphone));
    }

    #[test]
    fn listed_emulators_are_no_longer_starting() {
        let mut state = Shared {
            starting_avds: HashSet::from(["Pixel_9a".to_string(), "Other".to_string()]),
            ..Shared::default()
        };
        let emulator = device_info("emulator-5554", true, false);
        let avds = vec![
            AvdInfo {
                name: "Pixel_9a".to_string(),
                device: Some(emulator.clone()),
            },
            AvdInfo {
                name: "Other".to_string(),
                device: None,
            },
        ];
        publish_snapshot(&mut state, snapshot(vec![emulator], avds), 0);
        assert_eq!(state.starting_avds, HashSet::from(["Other".to_string()]));
    }

    #[test]
    fn starting_pair_replaces_solo_mirrors_for_both_phones_only() {
        let android_solo = Command::new("sleep").arg("30").spawn().unwrap();
        let other_solo = Command::new("sleep").arg("30").spawn().unwrap();
        let mut state = Shared {
            mirrors: HashMap::from([
                ("pixel".to_string(), android_solo),
                ("other-android".to_string(), other_solo),
            ]),
            starting_mirrors: HashSet::from([
                "ios:iphone".to_string(),
                "other-starting".to_string(),
            ]),
            ..Shared::default()
        };

        let keys = ["pixel".to_string(), "ios:iphone".to_string()];
        let (first_id, replaced) =
            begin_pair_start(&mut state, keys.clone()).expect("pair should start");
        assert_eq!(replaced.len(), 1);
        assert!(pair_start_still_wanted(&state, first_id));
        assert_eq!(state.pair_keys(), keys.to_vec());
        // Paired phones' solo entries are cleared; unrelated phones stay tracked
        assert!(!state.mirrors.contains_key("pixel"));
        assert!(!state.starting_mirrors.contains("ios:iphone"));
        assert!(state.mirrors.contains_key("other-android"));
        assert!(state.starting_mirrors.contains("other-starting"));

        // Second start while opening is ignored
        assert!(begin_pair_start(&mut state, keys.clone()).is_none());

        // Stop + restart for the same phones bumps the start id so an older worker won't match
        state.starting_pair = None;
        let (second_id, _) =
            begin_pair_start(&mut state, keys).expect("restarted pair should get a new id");
        assert_ne!(first_id, second_id);
        assert!(!pair_start_still_wanted(&state, first_id));
        assert!(pair_start_still_wanted(&state, second_id));

        stop_children_gracefully(replaced);
        if let Some(child) = state.mirrors.remove("other-android") {
            end_child(child);
        }
    }

    #[test]
    fn stop_children_gracefully_terminates_on_sigterm_and_kills_on_timeout() {
        // Ready-synced child that handles SIGTERM exits cleanly right away
        let mut graceful = Command::new("sh")
            .args([
                "-c",
                "trap 'kill $pid 2>/dev/null; exit 0' TERM; echo ready; sleep 30 & pid=$!; wait $pid",
            ])
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let mut line = String::new();
        BufReader::new(graceful.stdout.take().unwrap())
            .read_line(&mut line)
            .unwrap();
        assert_eq!(line.trim(), "ready");
        let started = Instant::now();
        stop_children_gracefully_with_timeout(vec![graceful], Duration::from_secs(2));
        assert!(started.elapsed() < Duration::from_secs(1));

        // Cancelling an in-flight solo start (removed from starting_mirrors by
        // begin_pair_start) gracefully terminates it via SIGTERM without tracking it
        let mut promoted = Command::new("sh")
            .args([
                "-c",
                "trap 'kill $pid 2>/dev/null; exit 0' TERM; echo ready; sleep 30 & pid=$!; wait $pid",
            ])
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        line.clear();
        BufReader::new(promoted.stdout.take().unwrap())
            .read_line(&mut line)
            .unwrap();
        assert_eq!(line.trim(), "ready");
        let promoted_pid = promoted.id();
        let shared = Arc::new(Mutex::new(Shared {
            starting_mirrors: HashSet::from(["pixel".to_string()]),
            ..Shared::default()
        }));
        let _ = begin_pair_start(
            &mut shared.lock().unwrap(),
            ["pixel".to_string(), "ios:iphone".to_string()],
        )
        .expect("pair should start");
        finish_mirror_start(
            &shared,
            &Context::default(),
            "pixel".to_string(),
            "Pixel",
            Ok((promoted, Vec::new())),
        );
        assert!(!shared.lock().unwrap().mirrors.contains_key("pixel"));
        let promoted_alive = Command::new("/bin/kill")
            .args(["-0", &promoted_pid.to_string()])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|status| status.success());
        assert!(!promoted_alive);

        // Child ignoring SIGTERM hits the timeout and falls back to SIGKILL
        let mut stubborn = Command::new("sh")
            .args(["-c", "trap '' TERM; echo ready; exec sleep 30"])
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        line.clear();
        BufReader::new(stubborn.stdout.take().unwrap())
            .read_line(&mut line)
            .unwrap();
        assert_eq!(line.trim(), "ready");
        let pid = stubborn.id();
        let started = Instant::now();
        stop_children_gracefully_with_timeout(vec![stubborn], Duration::from_millis(120));
        assert!(started.elapsed() >= Duration::from_millis(100));
        assert!(started.elapsed() < Duration::from_secs(1));
        // Give the reaper thread a moment, then verify the stubborn process is gone
        let kill_deadline = Instant::now() + Duration::from_secs(1);
        while Instant::now() < kill_deadline {
            let alive = Command::new("/bin/kill")
                .args(["-0", &pid.to_string()])
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status()
                .is_ok_and(|status| status.success());
            if !alive {
                break;
            }
            thread::sleep(Duration::from_millis(20));
        }
        let still_alive = Command::new("/bin/kill")
            .args(["-0", &pid.to_string()])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|status| status.success());
        assert!(!still_alive);
    }

    #[test]
    fn pane_rollback_touches_only_its_own_pane() {
        let child = std::process::Command::new("true").spawn().unwrap();
        let mut state = Shared {
            pair: Some(PairMirror {
                keys: ["android".to_string(), "ios:udid".to_string()],
                // The iPhone pane was hidden, then the Android one too
                shown: [false, false],
                pair_id: "udid".to_string(),
                child,
            }),
            ..Shared::default()
        };
        // Twin Mirror refused hiding the iPhone: only it comes back
        roll_back_pane(&mut state, "udid", 1, false);
        assert_eq!(state.pair.as_ref().unwrap().shown, [false, true]);
        // A refusal for a pane toggled again since leaves it as it is now
        roll_back_pane(&mut state, "udid", 1, false);
        assert_eq!(state.pair.as_ref().unwrap().shown, [false, true]);
        // Another pair's refusal changes nothing
        roll_back_pane(&mut state, "other", 0, false);
        assert_eq!(state.pair.as_ref().unwrap().shown, [false, true]);
        let _ = state.pair.take().unwrap().child.wait();
    }

    #[test]
    fn hiding_cancels_only_an_unscanned_pairing() {
        let progress = |kind| PairingProgress::new(kind, "", "");
        assert!(pairing_unscanned(&PairingPhase::Connecting {
            progress: progress(PairingProgressKind::WaitingForQrScan),
        }));
        assert!(!pairing_unscanned(&PairingPhase::Connecting {
            progress: progress(PairingProgressKind::CompletingPairing),
        }));
        assert!(!pairing_unscanned(&PairingPhase::Failed {
            message: String::new(),
        }));
    }

    #[test]
    fn xcode_app_is_the_one_devicectl_came_from() {
        let xcode = ToolInfo {
            available: true,
            detail: "/Applications/Xcode-beta.app/Contents/Developer/usr/bin/devicectl".to_string(),
            warnings: vec![],
        };
        assert_eq!(
            xcode_app(&xcode),
            Some(std::path::PathBuf::from("/Applications/Xcode-beta.app"))
        );
        assert_eq!(
            xcode_app(&ToolInfo {
                available: false,
                ..xcode
            }),
            None
        );
    }

    /// How a row reads, for checking `avd_rows`
    fn status(avd: &AvdInfo, launching: bool) -> &str {
        match &avd.device {
            Some(device) if device.ready => "Running",
            _ if launching => "Starting…",
            Some(device) => &device.state,
            None => "Stopped",
        }
    }

    fn device_info(serial: &str, is_emulator: bool, ready: bool) -> DeviceInfo {
        DeviceInfo {
            serial: serial.to_string(),
            mirror_key: serial.to_string(),
            name: serial.to_string(),
            ready,
            state: if ready { "device" } else { "offline" }.to_string(),
            is_emulator,
            is_watch: false,
            android_version: String::new(),
            wireless: false,
        }
    }

    #[test]
    fn mirror_key_collapses_endpoint_and_mdns_aliases() {
        let service = mdns_connect_service("adb-5C020DLCH0007Q-tfPgZw", "192.168.68.59:36375");
        let endpoint_device = adb_device("192.168.68.59:36375");
        let mdns_device = adb_device("adb-5C020DLCH0007Q-tfPgZw._adb-tls-connect._tcp");

        assert_eq!(
            mirror_key_for_device(&endpoint_device, std::slice::from_ref(&service)),
            "adb-5C020DLCH0007Q-tfPgZw._adb-tls-connect._tcp"
        );
        assert_eq!(
            mirror_key_for_device(&mdns_device, &[service]),
            "adb-5C020DLCH0007Q-tfPgZw._adb-tls-connect._tcp"
        );
    }

    #[test]
    fn mirror_key_normalizes_mdns_serial_without_service_snapshot() {
        let device = adb_device("adb-5C020DLCH0007Q-tfPgZw._adb-tls-connect._tcp.local");

        assert_eq!(
            mirror_key_for_device(&device, &[]),
            "adb-5C020DLCH0007Q-tfPgZw._adb-tls-connect._tcp"
        );
    }

    #[test]
    fn pairing_session_ownership_uses_cancel_token_identity() {
        let active_cancel = Arc::new(AtomicBool::new(false));
        let stale_cancel = Arc::new(AtomicBool::new(false));
        let state = Shared {
            pairing: Some(PairingSession {
                phase: PairingPhase::Connecting {
                    progress: PairingProgress::new(
                        PairingProgressKind::CompletingPairing,
                        "Pairing",
                        "Testing active session",
                    ),
                },
                cancel: active_cancel.clone(),
            }),
            ..Shared::default()
        };

        assert!(pairing_session_owns_cancel(&state, &active_cancel));
        assert!(!pairing_session_owns_cancel(&state, &stale_cancel));
    }

    #[test]
    fn watch_mirror_options_enable_round_frame_and_resolve_device_names() {
        let mut watch = device_info("192.168.1.44:37123", false, true);
        watch.name = "Pixel Watch 3".to_string();
        watch.is_watch = true;

        let defaults = PairOptions {
            height: 1071,
            gap: 12,
            android_title: String::new(),
            iphone_title: String::new(),
            touch_pointer: true,
            on_top: true,
            round: false,
            second_round: false,
            second_scale_permille: None,
        };
        let watch_opts = effective_mirror_options(&watch, defaults.clone(), "", 400);
        assert!(watch_opts.round);
        assert_eq!(watch_opts.height, 400);
        assert_eq!(watch_opts.android_title, "Pixel Watch 3");

        let custom_watch = effective_mirror_options(&watch, defaults.clone(), "My Watch", 360);
        assert_eq!(custom_watch.height, 360);
        assert_eq!(custom_watch.android_title, "My Watch");

        let mut phone = device_info("5C020DLCH0007Q", false, true);
        phone.name = "Pixel 10 Pro".to_string();
        let phone_opts = effective_mirror_options(&phone, defaults, "", 400);
        assert!(!phone_opts.round);
        assert_eq!(phone_opts.height, 1071);
        assert_eq!(phone_opts.android_title, "Pixel 10 Pro");
    }

    #[test]
    fn menu_connection_state_uses_ready_adb_devices() {
        let ready = adb_device("adb-ready._adb-tls-connect._tcp");
        let mut offline = adb_device("adb-offline._adb-tls-connect._tcp");
        offline.state = adb::DeviceState::Offline;

        assert!(!has_ready_adb_device(&[]));
        assert!(!has_ready_adb_device(std::slice::from_ref(&offline)));
        assert!(has_ready_adb_device(&[offline, ready]));
    }

    #[test]
    fn parses_live_mirror_info_reply_for_duplicate_window_guard() {
        let reply = r#"ok {"devices":[{"id":"48081JEAYW07ET","isWatch":true,"kind":"watch","side":"android","title":"Pixel Watch 3"},{"id":"adb-5C020DLCH0007Q-abc._adb-tls-connect._tcp","isWatch":false,"kind":"android","side":"android","title":"Pixel 10 Pro"}],"inputAllowed":true,"namedSession":false,"pid":13651}"#;
        let (pid, ids) = parse_mirror_info_reply(reply).expect("info reply should parse");
        assert_eq!(pid, 13651);
        assert_eq!(
            ids,
            vec![
                "48081JEAYW07ET".to_string(),
                "adb-5C020DLCH0007Q-abc._adb-tls-connect._tcp".to_string(),
            ]
        );
        assert!(parse_mirror_info_reply("error unknown command").is_none());
    }

    #[test]
    fn nearby_bonjour_device_detects_matching_online_usb_or_wifi_serial() {
        let usb_watch = device_info("48081JEAYW07ET", false, true);
        let offline_wifi_watch = DeviceInfo {
            serial: "adb-48081JEAYW07ET-K6BYwT._adb-tls-connect._tcp".to_string(),
            mirror_key: "adb-48081JEAYW07ET-K6BYwT._adb-tls-connect._tcp".to_string(),
            name: "Pixel Watch 3".to_string(),
            ready: false,
            state: "offline".to_string(),
            is_emulator: false,
            is_watch: true,
            android_version: String::new(),
            wireless: true,
        };
        let discovered = DiscoveredConnectDevice {
            instance: "adb-48081JEAYW07ET-K6BYwT".to_string(),
            hardware_serial: Some("48081JEAYW07ET".to_string()),
            endpoint: "192.168.68.70:43683".to_string(),
            name: "Pixel Watch 3".to_string(),
            is_watch: true,
        };

        assert!(device_already_online(&discovered, &[usb_watch]));
        assert!(!device_already_online(&discovered, &[offline_wifi_watch]));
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
}
