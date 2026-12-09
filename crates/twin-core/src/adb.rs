use std::collections::{HashMap, HashSet};
use std::env;
use std::ffi::{OsStr, OsString};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitStatus, Stdio};
use std::thread;
use std::time::Duration;

use anyhow::{Context, Result, bail};

use crate::command_path::resolve_program;
use crate::process::{Waited, wait_with_timeout};

const PAIRING_SERVICE_TYPE: &str = "_adb-tls-pairing._tcp";
const CONNECT_SERVICE_TYPE: &str = "_adb-tls-connect._tcp";
const ADB_DEFAULT_TIMEOUT: Duration = Duration::from_secs(10);
const ADB_STARTUP_TIMEOUT: Duration = Duration::from_secs(5);
const ADB_DEVICES_TIMEOUT: Duration = Duration::from_secs(5);
const ADB_MDNS_CHECK_TIMEOUT: Duration = Duration::from_secs(5);
const ADB_PAIR_CONNECT_TIMEOUT: Duration = Duration::from_secs(20);
const ADB_SHELL_TIMEOUT: Duration = Duration::from_secs(8);
/// The state `adb devices` shows on Linux without udev rules for the phone
const NO_PERMISSIONS: &str = "no permissions";

/// The adb Twin.app ships, from Google's platform-tools
const BUNDLED_ADB: &str = "Contents/Helpers/platform-tools/adb";

/// Where `uiautomator dump` writes when it cannot print to the terminal
const UI_DUMP_PATH: &str = "/sdcard/twin-window.xml";

#[derive(Debug, Clone)]
pub struct Adb {
    path: PathBuf,
}

#[derive(Debug, Clone)]
pub struct CommandResult {
    pub status: ExitStatus,
    pub stdout: String,
    pub stderr: String,
}

impl CommandResult {
    pub fn combined_output(&self) -> String {
        let stdout = self.stdout.trim();
        let stderr = self.stderr.trim();

        match (stdout.is_empty(), stderr.is_empty()) {
            (true, true) => String::new(),
            (false, true) => stdout.to_string(),
            (true, false) => stderr.to_string(),
            (false, false) => format!("{stdout}\n{stderr}"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AndroidDeviceMeta {
    pub version: String,
    pub is_watch: bool,
}

/// Whether `ro.build.characteristics` identifies a Wear OS watch (`nosdcard,watch`).
pub fn is_watch_characteristics(characteristics: &str) -> bool {
    characteristics
        .split(',')
        .any(|token| token.trim().eq_ignore_ascii_case("watch"))
}

fn parse_android_device_meta(output: &str) -> AndroidDeviceMeta {
    let mut parts = output.split("---");
    let version = parts.next().unwrap_or_default().trim().to_string();
    let characteristics = parts.next().unwrap_or_default().trim();
    AndroidDeviceMeta {
        version,
        is_watch: is_watch_characteristics(characteristics),
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdbDevice {
    pub serial: String,
    pub state: DeviceState,
    pub product: Option<String>,
    pub model: Option<String>,
    pub device: Option<String>,
    pub transport_id: Option<String>,
}

impl AdbDevice {
    pub fn display_name(&self) -> String {
        let model = self.model.as_ref().map(|model| model.replace('_', " "));

        if is_mdns_wireless_serial(&self.serial) {
            return model.unwrap_or_else(|| "Wireless ADB device".to_string());
        }

        match model {
            Some(model) => format!("{} {}", self.serial, model),
            None => self.serial.clone(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeviceState {
    Device,
    Offline,
    Unauthorized,
    Other(String),
}

impl DeviceState {
    fn from_adb(value: &str) -> Self {
        match value {
            "device" => Self::Device,
            "offline" => Self::Offline,
            "unauthorized" => Self::Unauthorized,
            other => Self::Other(other.to_string()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct MdnsService {
    pub instance: String,
    pub service_type: String,
    pub address: String,
}

impl MdnsService {
    pub fn is_pairing_service(&self) -> bool {
        normalize_service_type(&self.service_type) == PAIRING_SERVICE_TYPE
    }

    pub fn is_connect_service(&self) -> bool {
        normalize_service_type(&self.service_type) == CONNECT_SERVICE_TYPE
    }
}

impl Adb {
    pub fn resolve(override_path: Option<PathBuf>) -> Result<Self> {
        if let Some(path) = override_path {
            return Ok(Self {
                path: resolve_program("adb", Some(path))?,
            });
        }

        if let Some(path) = env::var_os("ADB") {
            return Ok(Self {
                path: resolve_program("adb", Some(PathBuf::from(path)))?,
            });
        }

        // Your own adb first, so one adb server serves the Android SDK and
        // Twin; else the one Twin.app ships
        match resolve_program("adb", None) {
            Ok(path) => Ok(Self { path }),
            Err(error) => match crate::bundle::find(BUNDLED_ADB) {
                Some(path) => Ok(Self { path }),
                None => Err(error),
            },
        }
    }

    #[cfg(test)]
    pub(crate) fn from_resolved_path(path: PathBuf) -> Self {
        Self { path }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn version(&self) -> Result<CommandResult> {
        let output = self.run_with_timeout(["version"], ADB_STARTUP_TIMEOUT)?;
        ensure_success("adb version", output)
    }

    pub fn mdns_check(&self) -> Result<CommandResult> {
        self.run_with_timeout(["mdns", "check"], ADB_MDNS_CHECK_TIMEOUT)
    }

    pub fn reset_server(&self) -> Result<()> {
        let _kill_output = self.run(["kill-server"])?;
        thread::sleep(Duration::from_secs(1));

        self.start_server()
    }

    pub fn start_server(&self) -> Result<()> {
        let start_output = self.run(["start-server"])?;
        ensure_success("adb start-server", start_output)?;

        Ok(())
    }

    pub fn devices(&self) -> Result<Vec<AdbDevice>> {
        let output = ensure_success(
            "adb devices -l",
            self.run_with_timeout(["devices", "-l"], ADB_DEVICES_TIMEOUT)?,
        )?;
        Ok(parse_devices(&output.stdout))
    }

    pub fn mdns_services(&self) -> Result<Vec<MdnsService>> {
        let output = ensure_success("adb mdns services", self.run(["mdns", "services"])?)?;
        Ok(parse_mdns_services(&output.stdout))
    }

    pub fn pair(&self, endpoint: &str, secret: &str) -> Result<CommandResult> {
        let output = self.run_with_timeout(["pair", endpoint, secret], ADB_PAIR_CONNECT_TIMEOUT)?;
        let combined = output.combined_output();

        if !output.status.success() {
            bail!("adb pair failed: {}", fallback_message(&combined));
        }

        if output_looks_failed(&combined) {
            bail!("adb pair failed: {}", fallback_message(&combined));
        }

        Ok(output)
    }

    pub fn connect(&self, endpoint: &str) -> Result<CommandResult> {
        let output = self.run_with_timeout(["connect", endpoint], ADB_PAIR_CONNECT_TIMEOUT)?;
        let combined = output.combined_output();

        if !output.status.success() {
            bail!("adb connect failed: {}", fallback_message(&combined));
        }

        if output_looks_failed(&combined) {
            bail!("adb connect failed: {}", fallback_message(&combined));
        }

        Ok(output)
    }

    pub fn disconnect(&self, endpoint: &str) -> Result<CommandResult> {
        let output = self.run_with_timeout(["disconnect", endpoint], ADB_PAIR_CONNECT_TIMEOUT)?;

        if !output.status.success() {
            bail!(
                "adb disconnect failed: {}",
                fallback_message(&output.combined_output())
            );
        }

        Ok(output)
    }

    pub fn reconnect_offline(&self) -> Result<CommandResult> {
        self.run(["reconnect", "offline"])
    }

    pub fn keepalive(&self, serial: &str) -> Result<()> {
        ensure_success(
            "adb shell true",
            self.run_with_timeout(["-s", serial, "shell", "true"], ADB_SHELL_TIMEOUT)?,
        )?;

        Ok(())
    }

    pub fn stay_awake(&self, serial: &str) -> Result<()> {
        ensure_success(
            "adb shell svc power stayon true",
            self.run_with_timeout(
                ["-s", serial, "shell", "svc", "power", "stayon", "true"],
                ADB_SHELL_TIMEOUT,
            )?,
        )?;

        Ok(())
    }

    pub fn emulator_avd_name(&self, serial: &str) -> Result<String> {
        let output = ensure_success(
            "adb emu avd name",
            self.run_with_timeout(["-s", serial, "emu", "avd", "name"], ADB_SHELL_TIMEOUT)?,
        )?;

        parse_emulator_avd_name(&output.stdout)
            .with_context(|| format!("adb did not report an AVD name for {serial}"))
    }

    /// Shuts an emulator down
    pub fn emu_kill(&self, serial: &str) -> Result<()> {
        ensure_success(
            "adb emu kill",
            self.run_with_timeout(["-s", serial, "emu", "kill"], ADB_SHELL_TIMEOUT)?,
        )?;
        Ok(())
    }

    /// The phone's Android release, "16"
    pub fn android_version(&self, serial: &str) -> Result<String> {
        let output = ensure_success(
            "adb shell getprop ro.build.version.release",
            self.run_with_timeout(
                ["-s", serial, "shell", "getprop", "ro.build.version.release"],
                ADB_SHELL_TIMEOUT,
            )?,
        )?;
        let version = output.stdout.trim();
        if version.is_empty() {
            bail!("adb did not report an Android version for {serial}");
        }
        Ok(version.to_string())
    }

    /// Reads Android release version and whether the device is a Wear OS watch
    /// (`ro.build.characteristics` contains `watch`) in one shell round-trip.
    pub fn android_device_meta(&self, serial: &str) -> Result<AndroidDeviceMeta> {
        let output = ensure_success(
            "adb shell getprop ro.build.version.release ro.build.characteristics",
            self.run_with_timeout(
                [
                    "-s",
                    serial,
                    "shell",
                    "getprop ro.build.version.release; echo '---'; getprop ro.build.characteristics",
                ],
                ADB_SHELL_TIMEOUT,
            )?,
        )?;
        Ok(parse_android_device_meta(&output.stdout))
    }

    pub fn wifi_status(&self, serial: &str) -> Result<String> {
        let output = self.run(["-s", serial, "shell", "cmd", "wifi", "status"])?;
        let combined = output.combined_output();

        if output.status.success() && !combined.trim().is_empty() {
            return Ok(summarize_wifi_status(&combined));
        }

        let output = ensure_success(
            "adb shell dumpsys wifi",
            self.run(["-s", serial, "shell", "dumpsys", "wifi"])?,
        )?;

        Ok(summarize_wifi_status(&output.combined_output()))
    }

    pub fn dump_ui_hierarchy(&self, serial: &str) -> Result<String> {
        let direct_output =
            self.run(["-s", serial, "exec-out", "uiautomator", "dump", "/dev/tty"])?;
        let direct_text = direct_output.combined_output();

        if direct_output.status.success() && direct_text.contains("<hierarchy") {
            return Ok(direct_text);
        }

        // The file sits on shared storage: never read a stale dump, and never
        // leave the screen's text behind
        let remove_dump = || {
            let _ = self.run(["-s", serial, "shell", "rm", "-f", UI_DUMP_PATH]);
        };
        remove_dump();
        let hierarchy = self.dump_ui_hierarchy_to_file(serial);
        remove_dump();
        hierarchy
    }

    fn dump_ui_hierarchy_to_file(&self, serial: &str) -> Result<String> {
        let dump_output = ensure_success(
            "adb shell uiautomator dump",
            self.run(["-s", serial, "shell", "uiautomator", "dump", UI_DUMP_PATH])?,
        )?;
        let dump_text = dump_output.combined_output();
        if ui_dump_failed(&dump_text) {
            bail!("adb shell uiautomator dump failed: {dump_text}");
        }

        let cat_output = ensure_success(
            "adb exec-out cat",
            self.run(["-s", serial, "exec-out", "cat", UI_DUMP_PATH])?,
        )?;
        let hierarchy = cat_output.combined_output();
        if !hierarchy.contains("<hierarchy") {
            bail!(
                "uiautomator did not write a screen hierarchy: {}",
                fallback_message(&hierarchy)
            );
        }

        Ok(hierarchy)
    }

    fn run<I, S>(&self, args: I) -> Result<CommandResult>
    where
        I: IntoIterator<Item = S>,
        S: AsRef<OsStr>,
    {
        self.run_with_timeout(args, ADB_DEFAULT_TIMEOUT)
    }

    fn run_with_timeout<I, S>(&self, args: I, timeout: Duration) -> Result<CommandResult>
    where
        I: IntoIterator<Item = S>,
        S: AsRef<OsStr>,
    {
        let args: Vec<OsString> = args
            .into_iter()
            .map(|arg| arg.as_ref().to_os_string())
            .collect();
        let command_display = command_display(&self.path, &args);
        let child = Command::new(&self.path)
            .args(&args)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .with_context(|| format!("failed to run {}", self.path.display()))?;

        match wait_with_timeout(child, timeout)
            .with_context(|| format!("failed to wait for {command_display}"))?
        {
            Waited::Exited(output) => Ok(CommandResult {
                status: output.status,
                stdout: String::from_utf8_lossy(&output.stdout).into_owned(),
                stderr: String::from_utf8_lossy(&output.stderr).into_owned(),
            }),
            Waited::TimedOut(output) => {
                let combined = String::from_utf8_lossy(&output.stderr);

                bail!(
                    "{command_display} timed out after {} seconds{}",
                    timeout.as_secs(),
                    timeout_hint(&combined)
                );
            }
        }
    }
}

/// The command as errors show it, with `adb pair`'s pairing code masked
fn command_display(path: &std::path::Path, args: &[OsString]) -> String {
    let pairing = args.first().is_some_and(|arg| arg == "pair");
    let mut parts = vec![path.display().to_string()];
    parts.extend(args.iter().enumerate().map(|(index, arg)| {
        if pairing && index == 2 {
            "******".to_string()
        } else {
            arg.to_string_lossy().to_string()
        }
    }));
    parts.join(" ")
}

fn timeout_hint(stderr: &str) -> String {
    let stderr = stderr.trim();

    if stderr.is_empty() {
        ". Try `twin --reset-adb` or `adb kill-server` if ADB is wedged.".to_string()
    } else {
        format!(
            ": {}. Try `twin --reset-adb` or `adb kill-server` if ADB is wedged.",
            fallback_message(stderr)
        )
    }
}

pub fn connect_service_candidates(
    services: &[MdnsService],
    pairing_address: &str,
    baseline_services: &HashSet<MdnsService>,
) -> Vec<MdnsService> {
    let pairing_host = endpoint_host(pairing_address);
    let connect_services: Vec<_> = services
        .iter()
        .filter(|service| service.is_connect_service())
        .cloned()
        .collect();

    let same_host_new: Vec<_> = connect_services
        .iter()
        .filter(|service| {
            endpoint_host(&service.address) == pairing_host && !baseline_services.contains(service)
        })
        .cloned()
        .collect();

    if !same_host_new.is_empty() {
        return same_host_new;
    }

    let same_host: Vec<_> = connect_services
        .iter()
        .filter(|service| endpoint_host(&service.address) == pairing_host)
        .cloned()
        .collect();

    if !same_host.is_empty() {
        return same_host;
    }

    Vec::new()
}

pub fn matching_ready_device(
    devices: &[AdbDevice],
    expected_serial: &str,
    baseline_serials: &HashSet<String>,
) -> Option<AdbDevice> {
    let expected_host = endpoint_host(expected_serial);
    let ready_devices: Vec<_> = devices
        .iter()
        .filter(|device| device.state == DeviceState::Device)
        .cloned()
        .collect();

    if let Some(device) = ready_devices
        .iter()
        .find(|device| device.serial == expected_serial)
        .cloned()
    {
        return Some(device);
    }

    if let Some(device) = ready_devices
        .iter()
        .find(|device| endpoint_host(&device.serial) == expected_host)
        .cloned()
    {
        return Some(device);
    }

    let new_ready_devices: Vec<_> = ready_devices
        .into_iter()
        .filter(|device| !baseline_serials.contains(&device.serial))
        .collect();

    if new_ready_devices.len() == 1 {
        return Some(new_ready_devices[0].clone());
    }

    None
}

pub fn matching_ready_device_for_connect_service(
    devices: &[AdbDevice],
    service: &MdnsService,
    baseline_serials: &HashSet<String>,
) -> Option<AdbDevice> {
    devices
        .iter()
        .filter(|device| device.state == DeviceState::Device)
        .filter(|device| !baseline_serials.contains(&device.serial))
        .find(|device| device_matches_connect_service(device, service))
        .cloned()
}

pub fn dedupe_ready_devices(devices: Vec<AdbDevice>, services: &[MdnsService]) -> Vec<AdbDevice> {
    let mut deduped = Vec::new();
    let mut wireless_positions = HashMap::new();

    for device in devices {
        let Some(key) = wireless_transport_key(&device, services) else {
            deduped.push(device);
            continue;
        };

        if let Some(index) = wireless_positions.get(&key).copied() {
            if preferred_wireless_alias(&device, &deduped[index]) {
                deduped[index] = device;
            }
        } else {
            wireless_positions.insert(key, deduped.len());
            deduped.push(device);
        }
    }

    deduped
}

pub fn duplicate_wireless_endpoint_aliases(
    devices: &[AdbDevice],
    services: &[MdnsService],
) -> Vec<String> {
    services
        .iter()
        .filter(|service| service.is_connect_service())
        .filter_map(|service| {
            let has_endpoint_alias = devices.iter().any(|device| {
                device.state == DeviceState::Device && device.serial == service.address
            });
            let has_mdns_alias = devices.iter().any(|device| {
                device.state == DeviceState::Device
                    && serial_matches_connect_service(&device.serial, service)
            });

            if has_endpoint_alias && has_mdns_alias {
                Some(service.address.clone())
            } else {
                None
            }
        })
        .collect()
}

pub fn connect_serial_from_output(output: &str) -> Option<String> {
    output.lines().find_map(|line| {
        let line = line.trim();
        let serial = line
            .strip_prefix("connected to ")
            .or_else(|| line.strip_prefix("already connected to "))?;

        serial.split_whitespace().next().map(ToString::to_string)
    })
}

pub fn pairing_error_is_retryable(message: &str) -> bool {
    let message = message.to_ascii_lowercase();

    [
        "protocol fault",
        "couldn't read status",
        "could not read status",
        "connection refused",
        "connection reset",
        "failed to connect",
        "network is unreachable",
        "no route to host",
        "timed out",
        "timeout",
    ]
    .iter()
    .any(|needle| message.contains(needle))
}

/// The host of `host:port`; a serial with no numeric port (`usb:1-1`,
/// `R5CT123ABC`) is its own host
pub fn endpoint_host(endpoint: &str) -> String {
    let endpoint = endpoint.trim();

    if let Some((host, port)) = endpoint.rsplit_once(':')
        && port.parse::<u16>().is_ok()
    {
        return host
            .trim_start_matches('[')
            .trim_end_matches(']')
            .to_string();
    }

    endpoint.to_string()
}

pub fn connect_services(services: &[MdnsService]) -> HashSet<MdnsService> {
    services
        .iter()
        .filter(|service| service.is_connect_service())
        .cloned()
        .collect()
}

pub fn device_matches_connect_service(device: &AdbDevice, service: &MdnsService) -> bool {
    device.serial == service.address || serial_matches_connect_service(&device.serial, service)
}

fn wireless_transport_key(device: &AdbDevice, services: &[MdnsService]) -> Option<String> {
    if device.state != DeviceState::Device {
        return None;
    }

    services
        .iter()
        .filter(|service| service.is_connect_service())
        .find(|service| device_matches_connect_service(device, service))
        .map(|service| service.address.clone())
}

pub fn serial_matches_connect_service(serial: &str, service: &MdnsService) -> bool {
    let serial = normalize_mdns_serial(serial);
    let service_serial = connect_service_serial(service);

    serial == service_serial
}

pub fn connect_service_serial(service: &MdnsService) -> String {
    format!(
        "{}.{}",
        service.instance.trim_end_matches('.'),
        normalize_service_type(&service.service_type)
    )
}

pub fn normalize_mdns_serial(serial: &str) -> String {
    serial
        .trim()
        .trim_end_matches('.')
        .trim_end_matches(".local")
        .trim_end_matches('.')
        .to_string()
}

pub fn is_mdns_wireless_serial(serial: &str) -> bool {
    normalize_mdns_serial(serial).ends_with(CONNECT_SERVICE_TYPE)
}

fn preferred_wireless_alias(candidate: &AdbDevice, current: &AdbDevice) -> bool {
    is_mdns_wireless_serial(&candidate.serial) && is_endpoint_serial(&current.serial)
}

fn is_endpoint_serial(serial: &str) -> bool {
    let Some((_host, port)) = serial.rsplit_once(':') else {
        return false;
    };

    port.parse::<u16>().is_ok()
}

pub fn error_is_timeout(error: &anyhow::Error) -> bool {
    error
        .chain()
        .any(|cause| cause.to_string().contains(" timed out after "))
}

pub fn ready_device_serials(devices: &[AdbDevice]) -> HashSet<String> {
    devices
        .iter()
        .filter(|device| device.state == DeviceState::Device)
        .map(|device| device.serial.clone())
        .collect()
}

pub fn parse_devices(output: &str) -> Vec<AdbDevice> {
    output
        .lines()
        .filter_map(|line| {
            let line = line.trim();

            if line.is_empty() || line.starts_with("List of devices") {
                return None;
            }

            let serial = line.split_whitespace().next()?;
            let rest = line[serial.len()..].trim_start();
            let serial = serial.to_string();
            // Linux without udev rules: "no permissions (user in plugdev
            // group; are your udev rules wrong?); see [...] usb:1-1"
            let (state, details) = if rest.starts_with(NO_PERMISSIONS) {
                (DeviceState::Other(NO_PERMISSIONS.to_string()), rest)
            } else {
                let state = rest.split_whitespace().next()?;
                (DeviceState::from_adb(state), &rest[state.len()..])
            };

            let mut product = None;
            let mut model = None;
            let mut device = None;
            let mut transport_id = None;

            for token in details.split_whitespace() {
                if let Some(value) = token.strip_prefix("product:") {
                    product = Some(value.to_string());
                } else if let Some(value) = token.strip_prefix("model:") {
                    model = Some(value.to_string());
                } else if let Some(value) = token.strip_prefix("device:") {
                    device = Some(value.to_string());
                } else if let Some(value) = token.strip_prefix("transport_id:") {
                    transport_id = Some(value.to_string());
                }
            }

            Some(AdbDevice {
                serial,
                state,
                product,
                model,
                device,
                transport_id,
            })
        })
        .collect()
}

pub fn parse_mdns_services(output: &str) -> Vec<MdnsService> {
    output
        .lines()
        .filter_map(|line| {
            let line = line.trim();

            if line.is_empty() || line.starts_with("List of discovered") {
                return None;
            }

            // adb separates the columns with tabs, and an instance name can
            // hold spaces; older output used spaces only
            let parts: Vec<&str> = if line.contains('\t') {
                line.split('\t')
                    .map(str::trim)
                    .filter(|part| !part.is_empty())
                    .collect()
            } else {
                line.split_whitespace().collect()
            };
            let [instance, service_type, address, ..] = parts[..] else {
                return None;
            };
            let instance = instance.to_string();
            let service_type = normalize_service_type(service_type);
            let address = address.to_string();

            Some(MdnsService {
                instance,
                service_type,
                address,
            })
        })
        .collect()
}

fn parse_emulator_avd_name(output: &str) -> Option<String> {
    output
        .lines()
        .map(str::trim)
        .find(|line| !line.is_empty() && *line != "OK")
        .map(ToString::to_string)
}

fn normalize_service_type(service_type: &str) -> String {
    service_type.trim_end_matches('.').to_string()
}

fn ensure_success(command: &str, output: CommandResult) -> Result<CommandResult> {
    if output.status.success() {
        return Ok(output);
    }

    bail!(
        "{command} failed: {}",
        fallback_message(&output.combined_output())
    )
}

/// uiautomator reports some failures with exit 0 and an `ERROR:` line
fn ui_dump_failed(output: &str) -> bool {
    output.contains("ERROR:")
}

fn output_looks_failed(output: &str) -> bool {
    let output = output.to_ascii_lowercase();
    output.contains("failed")
        || output.contains("unable")
        || output.contains("cannot")
        || output.contains("error:")
}

fn fallback_message(output: &str) -> String {
    let output = output.trim();

    if output.is_empty() {
        "command exited without output".to_string()
    } else {
        output.to_string()
    }
}

fn summarize_wifi_status(output: &str) -> String {
    let mut lines = Vec::new();

    for line in output.lines() {
        let line = line.trim();
        let lower = line.to_ascii_lowercase();

        if line.is_empty() {
            continue;
        }

        if lower.contains("ssid")
            || lower.contains("bssid")
            || lower.contains("rssi")
            || lower.contains("frequency")
            || lower.contains("link speed")
            || lower.contains("wifi is")
            || lower.contains("wi-fi is")
            || lower.contains("connected")
        {
            lines.push(line.to_string());
        }

        if lines.len() >= 8 {
            break;
        }
    }

    if lines.is_empty() {
        output.lines().take(6).collect::<Vec<_>>().join(" | ")
    } else {
        lines.join(" | ")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn masks_the_pairing_code_in_command_display() {
        let path = Path::new("/usr/bin/adb");
        let args = |args: &[&str]| args.iter().map(OsString::from).collect::<Vec<_>>();

        assert_eq!(
            command_display(path, &args(&["pair", "192.168.1.5:41234", "482915"])),
            "/usr/bin/adb pair 192.168.1.5:41234 ******"
        );
        assert_eq!(
            command_display(path, &args(&["connect", "192.168.1.5:5555"])),
            "/usr/bin/adb connect 192.168.1.5:5555"
        );
    }

    #[cfg(unix)]
    #[test]
    fn times_out_even_when_a_grandchild_holds_the_pipes() {
        let adb = Adb::from_resolved_path(PathBuf::from("/bin/sh"));
        let started = std::time::Instant::now();
        // `; :` makes sh fork, so the sleep outlives the killed sh
        let error = adb
            .run_with_timeout(["-c", "sleep 5; :"], Duration::from_millis(300))
            .expect_err("a sleeping child should time out");

        assert!(format!("{error:#}").contains("/bin/sh -c sleep 5; : timed out after 0 seconds"));
        assert!(started.elapsed() < Duration::from_millis(1500));
    }

    #[test]
    fn parses_adb_devices() {
        let devices = parse_devices(
            r#"
List of devices attached
R5CT123ABC device product:foo model:Pixel_8 device:bar transport_id:1
192.168.1.50:42131 device product:foo model:Pixel_8_Pro device:bar
emulator-5554 offline
ZY22 unauthorized
"#,
        );

        assert_eq!(devices.len(), 4);
        assert_eq!(devices[0].serial, "R5CT123ABC");
        assert_eq!(devices[0].state, DeviceState::Device);
        assert_eq!(devices[0].model.as_deref(), Some("Pixel_8"));
        assert_eq!(devices[1].serial, "192.168.1.50:42131");
        assert_eq!(devices[2].state, DeviceState::Offline);
        assert_eq!(devices[3].state, DeviceState::Unauthorized);
    }

    #[test]
    fn run_with_timeout_captures_command_output() {
        let adb = Adb {
            path: PathBuf::from("sh"),
        };
        let output = adb
            .run_with_timeout(["-c", "printf ok"], Duration::from_secs(2))
            .unwrap();

        assert!(output.status.success());
        assert_eq!(output.stdout, "ok");
    }

    #[test]
    fn run_with_timeout_stops_stuck_command() {
        let adb = Adb {
            path: PathBuf::from("sh"),
        };
        let error = adb
            .run_with_timeout(["-c", "sleep 2"], Duration::from_millis(50))
            .unwrap_err();

        assert!(format!("{error:#}").contains("timed out"));
    }

    #[test]
    fn detects_timeout_errors_in_context_chain() {
        let error = anyhow::anyhow!("adb devices -l timed out after 10 seconds")
            .context("checking connected phones");

        assert!(error_is_timeout(&error));
        assert!(!error_is_timeout(&anyhow::anyhow!("adb devices failed")));
    }

    #[test]
    fn parses_mdns_services() {
        let services = parse_mdns_services(
            r#"
List of discovered mdns services
studio-AbCdEf1234 _adb-tls-pairing._tcp. 192.168.1.23:37199
adb-XYZ-QXjCrW _adb-tls-connect._tcp 192.168.1.23:40233
ignored _printer._tcp 192.168.1.10:1234
"#,
        );

        assert_eq!(services.len(), 3);
        assert!(services[0].is_pairing_service());
        assert!(services[1].is_connect_service());
        assert_eq!(services[1].address, "192.168.1.23:40233");
    }

    #[test]
    fn parses_emulator_avd_name() {
        assert_eq!(
            parse_emulator_avd_name("Pixel_9a\nOK\n").as_deref(),
            Some("Pixel_9a")
        );
        assert_eq!(parse_emulator_avd_name("\nOK\n"), None);
    }

    #[test]
    fn extracts_connect_serial() {
        assert_eq!(
            connect_serial_from_output("connected to 192.168.1.23:40233\n").as_deref(),
            Some("192.168.1.23:40233")
        );
        assert_eq!(
            connect_serial_from_output("already connected to 192.168.1.23:40233\n").as_deref(),
            Some("192.168.1.23:40233")
        );
        assert_eq!(connect_serial_from_output("nope"), None);
    }

    #[test]
    fn classifies_transient_pairing_errors() {
        assert!(pairing_error_is_retryable(
            "adb pair failed: error: protocol fault (couldn't read status message): Undefined error: 0"
        ));
        assert!(pairing_error_is_retryable(
            "adb pair failed: failed to connect to 192.168.68.54:37197"
        ));
        assert!(!pairing_error_is_retryable(
            "adb pair failed: wrong password or connection was dropped"
        ));
    }

    #[test]
    fn extracts_endpoint_host() {
        for (endpoint, host) in [
            ("192.168.1.23:40233", "192.168.1.23"),
            ("[fe80::1]:40233", "fe80::1"),
            ("usb:1-1", "usb:1-1"),
            ("R5CT123ABC", "R5CT123ABC"),
            ("emulator-5554", "emulator-5554"),
            ("pixel.local:37197", "pixel.local"),
        ] {
            assert_eq!(endpoint_host(endpoint), host, "{endpoint}");
        }
    }

    #[test]
    fn normalizes_mdns_serials() {
        for serial in [
            "adb-XYZ._adb-tls-connect._tcp",
            "adb-XYZ._adb-tls-connect._tcp.",
            "adb-XYZ._adb-tls-connect._tcp.local",
            "adb-XYZ._adb-tls-connect._tcp.local.",
        ] {
            assert_eq!(
                normalize_mdns_serial(serial),
                "adb-XYZ._adb-tls-connect._tcp",
                "{serial}"
            );
            assert!(is_mdns_wireless_serial(serial), "{serial}");
        }
    }

    #[test]
    fn parses_tab_separated_mdns_services_with_spaces_in_names() {
        let services = parse_mdns_services(
            "List of discovered mdns services\n\
             Studio Pixel 10\t_adb-tls-pairing._tcp\t192.168.1.23:37199\n\
             adb-XYZ-QXjCrW\t_adb-tls-connect._tcp.\t192.168.1.23:40233\n\
             broken\t_adb-tls-connect._tcp\n",
        );

        assert_eq!(
            services,
            vec![
                MdnsService {
                    instance: "Studio Pixel 10".to_string(),
                    service_type: PAIRING_SERVICE_TYPE.to_string(),
                    address: "192.168.1.23:37199".to_string(),
                },
                MdnsService {
                    instance: "adb-XYZ-QXjCrW".to_string(),
                    service_type: CONNECT_SERVICE_TYPE.to_string(),
                    address: "192.168.1.23:40233".to_string(),
                },
            ]
        );
    }

    #[test]
    fn parses_linux_no_permissions_devices() {
        let devices = parse_devices(
            "List of devices attached\n\
             0A1B2C3D4E\tno permissions (missing udev rules? user is in the plugdev group); see [http://developer.android.com/tools/device.html] usb:3-4 transport_id:2\n",
        );

        assert_eq!(devices.len(), 1);
        assert_eq!(devices[0].serial, "0A1B2C3D4E");
        assert_eq!(
            devices[0].state,
            DeviceState::Other("no permissions".to_string())
        );
        assert_eq!(devices[0].transport_id.as_deref(), Some("2"));
    }

    #[test]
    fn flags_uiautomator_errors_reported_with_exit_zero() {
        assert!(ui_dump_failed(
            "ERROR: null root node returned by UiTestAutomationBridge."
        ));
        assert!(!ui_dump_failed(
            "UI hierchary dumped to: /sdcard/twin-window.xml"
        ));
    }

    /// Random adb-like lines never panic the parsers
    #[test]
    fn parsers_survive_generated_input() {
        use rand::{Rng, SeedableRng};

        let pieces = [
            "List of devices attached",
            "device",
            "offline",
            "no permissions",
            "usb:1-1",
            "model:Pixel_8",
            "_adb-tls-connect._tcp",
            "_adb-tls-pairing._tcp.",
            "192.168.1.5:5555",
            "[fe80::1]:5",
            ":",
            ".local.",
            "\t",
            " ",
            "\n",
            "é",
            "",
            "transport_id:",
        ];
        let mut rng = rand::rngs::StdRng::seed_from_u64(7);
        for _ in 0..2_000 {
            let input: String = (0..rng.gen_range(0..12))
                .map(|_| pieces[rng.gen_range(0..pieces.len())])
                .collect();
            let _ = parse_devices(&input);
            let _ = parse_mdns_services(&input);
            let _ = endpoint_host(&input);
            let _ = normalize_mdns_serial(&input);
            let _ = connect_serial_from_output(&input);
        }
    }

    #[test]
    fn connect_candidates_prefer_new_same_host_services() {
        let old_same_host = MdnsService {
            instance: "adb-old".to_string(),
            service_type: CONNECT_SERVICE_TYPE.to_string(),
            address: "192.168.1.23:11111".to_string(),
        };
        let new_same_host = MdnsService {
            instance: "adb-new".to_string(),
            service_type: CONNECT_SERVICE_TYPE.to_string(),
            address: "192.168.1.23:22222".to_string(),
        };
        let new_other_host = MdnsService {
            instance: "adb-other".to_string(),
            service_type: CONNECT_SERVICE_TYPE.to_string(),
            address: "192.168.1.99:33333".to_string(),
        };
        let baseline = HashSet::from([old_same_host.clone()]);

        let candidates = connect_service_candidates(
            &[old_same_host, new_other_host, new_same_host.clone()],
            "192.168.1.23:37199",
            &baseline,
        );

        assert_eq!(candidates, vec![new_same_host]);
    }

    #[test]
    fn connect_candidates_do_not_fallback_to_other_hosts() {
        let new_other_host = MdnsService {
            instance: "adb-other".to_string(),
            service_type: CONNECT_SERVICE_TYPE.to_string(),
            address: "192.168.1.99:33333".to_string(),
        };

        let candidates =
            connect_service_candidates(&[new_other_host], "192.168.1.23:37199", &HashSet::new());

        assert!(candidates.is_empty());
    }

    #[test]
    fn matching_ready_device_prefers_expected_serial_then_host() {
        let baseline = HashSet::from(["R5CT123ABC".to_string()]);
        let devices = parse_devices(
            r#"
List of devices attached
R5CT123ABC device product:foo model:Old_Device device:bar transport_id:1
192.168.1.23:40233 device product:foo model:Pixel_8_Pro device:bar
"#,
        );

        let matched = matching_ready_device(&devices, "192.168.1.23:40100", &baseline)
            .expect("expected matching same-host wireless device");

        assert_eq!(matched.serial, "192.168.1.23:40233");
    }

    #[test]
    fn matches_ready_mdns_device_for_connect_service() {
        let service = MdnsService {
            instance: "adb-5C020DLCH0007Q-tfPgZw".to_string(),
            service_type: CONNECT_SERVICE_TYPE.to_string(),
            address: "192.168.68.59:36375".to_string(),
        };
        let devices = parse_devices(
            r#"
List of devices attached
adb-5C020DLCH0007Q-tfPgZw._adb-tls-connect._tcp device product:foo model:Pixel_10_Pro device:bar
"#,
        );

        let matched =
            matching_ready_device_for_connect_service(&devices, &service, &HashSet::new())
                .expect("expected mDNS ADB transport to match its service");

        assert_eq!(
            matched.serial,
            "adb-5C020DLCH0007Q-tfPgZw._adb-tls-connect._tcp"
        );
        assert_eq!(matched.display_name(), "Pixel 10 Pro");
    }

    #[test]
    fn dedupes_ip_and_mdns_aliases_for_same_wireless_transport() {
        let service = MdnsService {
            instance: "adb-5C020DLCH0007Q-tfPgZw".to_string(),
            service_type: CONNECT_SERVICE_TYPE.to_string(),
            address: "192.168.68.59:36375".to_string(),
        };
        let devices = parse_devices(
            r#"
List of devices attached
192.168.68.59:36375 device product:foo model:Pixel_10_Pro device:bar
adb-5C020DLCH0007Q-tfPgZw._adb-tls-connect._tcp device product:foo model:Pixel_10_Pro device:bar
"#,
        );

        let deduped = dedupe_ready_devices(devices, &[service]);

        assert_eq!(deduped.len(), 1);
        assert_eq!(
            deduped[0].serial,
            "adb-5C020DLCH0007Q-tfPgZw._adb-tls-connect._tcp"
        );
        assert_eq!(deduped[0].display_name(), "Pixel 10 Pro");
    }

    #[test]
    fn identifies_duplicate_endpoint_aliases_to_disconnect() {
        let service = MdnsService {
            instance: "adb-5C020DLCH0007Q-tfPgZw".to_string(),
            service_type: CONNECT_SERVICE_TYPE.to_string(),
            address: "192.168.68.59:36375".to_string(),
        };
        let devices = parse_devices(
            r#"
List of devices attached
192.168.68.59:36375 device product:foo model:Pixel_10_Pro device:bar
adb-5C020DLCH0007Q-tfPgZw._adb-tls-connect._tcp device product:foo model:Pixel_10_Pro device:bar
"#,
        );

        assert_eq!(
            duplicate_wireless_endpoint_aliases(&devices, &[service]),
            vec!["192.168.68.59:36375"]
        );
    }

    #[test]
    fn parses_android_device_meta_for_phone_and_watch() {
        assert_eq!(
            parse_android_device_meta("15\n---\nnosdcard,watch\n"),
            AndroidDeviceMeta {
                version: "15".to_string(),
                is_watch: true,
            }
        );
        assert_eq!(
            parse_android_device_meta("17\n---\nnosdcard\n"),
            AndroidDeviceMeta {
                version: "17".to_string(),
                is_watch: false,
            }
        );
        assert!(is_watch_characteristics("watch"));
        assert!(is_watch_characteristics("nosdcard, watch, default"));
        assert!(!is_watch_characteristics("smartwatch_case"));
    }

    #[test]
    fn summarizes_wifi_status_lines() {
        let summary = summarize_wifi_status(
            r#"
Wifi is enabled
Random line
SSID: "Lab"
BSSID: 12:34:56:78:90:ab
RSSI: -66
Frequency: 5180
Link speed: 433Mbps
"#,
        );

        assert_eq!(
            summary,
            "Wifi is enabled | SSID: \"Lab\" | BSSID: 12:34:56:78:90:ab | RSSI: -66 | Frequency: 5180 | Link speed: 433Mbps"
        );
    }
}
