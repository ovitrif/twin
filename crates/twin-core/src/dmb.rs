//! iPhones on USB through [dmb](https://github.com/ovitrif/dmb): listing them and
//! opening their mirror, which dmb draws in the same window style as scrcpy's.

use std::path::PathBuf;
use std::process::{Child, Command, Stdio};

use anyhow::{Context, Result, bail};
use serde::Deserialize;

use crate::bundle;
use crate::emulator::output_with_timeout;

const STATUS_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(20);
use crate::command_path::resolve_program;

/// dmb inside Twin.app, beside the mirror windows it opens
const BUNDLED_DMB: &str = "Contents/Helpers/Twin Mirror.app/Contents/MacOS/dmb";

#[derive(Debug, Clone, PartialEq, Eq, Deserialize, serde::Serialize)]
pub struct Iphone {
    pub udid: String,
    pub name: String,
    pub model: String,
    /// "27.0"; empty from a dmb older than this field
    #[serde(default, rename = "osVersion")]
    pub os_version: String,
}

#[derive(Deserialize)]
struct Status {
    devices: Vec<Iphone>,
}

pub struct Dmb {
    path: PathBuf,
}

impl Dmb {
    /// `TWIN_DMB` (tests and demos), else the dmb inside Twin.app's mirror,
    /// else one on PATH (a dev build)
    pub fn resolve() -> Result<Self> {
        let path = match dmb_override(std::env::var_os("TWIN_DMB")) {
            Some(path) => path,
            None => match bundle::find(BUNDLED_DMB) {
                Some(path) => path,
                None => resolve_program("dmb", None)?,
            },
        };
        Ok(Self { path })
    }

    pub fn iphones(&self) -> Result<Vec<Iphone>> {
        let mut command = Command::new(&self.path);
        command
            .args(["status", "--json"])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        // A hung CoreDevice must not hold up the device list
        let output = output_with_timeout(command, STATUS_TIMEOUT, "dmb status")?;
        if !output.status.success() {
            bail!(
                "dmb status: {}",
                String::from_utf8_lossy(&output.stderr).trim()
            );
        }
        parse_status(&String::from_utf8_lossy(&output.stdout))
    }

    /// The mirror for this iPhone; dmb stays running while it is open and the
    /// mirror quits when dmb ends, so killing the child closes the window.
    /// `height` is the window height in points, as for scrcpy; 0 or an empty
    /// title leaves dmb's default; `touch_pointer` off keeps macOS's pointer.
    pub fn spawn_mirror(
        &self,
        udid: &str,
        height: u32,
        title: &str,
        touch_pointer: bool,
        on_top: bool,
    ) -> Result<Child> {
        let mut command = Command::new(&self.path);
        command.args(["mirror", "--wait", "--udid", udid]);
        add_window_args(&mut command, height, touch_pointer);
        if !title.is_empty() {
            command.args(["--title", title]);
        }
        if on_top {
            command.arg("--on-top");
        }
        Self::spawn(command)
    }

    /// Side by side: this Android phone and this iPhone side by side in one
    /// window, `gap` points apart, through dmb's own scrcpy client.
    pub fn spawn_pair(&self, serial: &str, udid: &str, options: &PairOptions) -> Result<Child> {
        let mut command = Command::new(&self.path);
        command.args(["devices", "--wait", "--serial", serial, "--udid", udid]);
        command.args(["--gap", &options.gap.to_string()]);
        add_window_args(&mut command, options.height, options.touch_pointer);
        if options.on_top {
            command.arg("--on-top");
        }
        if !options.android_title.is_empty() {
            command.args(["--android-title", &options.android_title]);
        }
        if !options.iphone_title.is_empty() {
            command.args(["--iphone-title", &options.iphone_title]);
        }
        Self::spawn(command)
    }

    /// Side by side: two Android devices (e.g. phone and Wear OS watch) in one
    /// Twin Mirror window, `gap` points apart.
    pub fn spawn_android_pair(
        &self,
        left_serial: &str,
        right_serial: &str,
        options: &PairOptions,
    ) -> Result<Child> {
        Self::spawn(self.android_pair_command(left_serial, right_serial, options))
    }

    fn android_pair_command(
        &self,
        left_serial: &str,
        right_serial: &str,
        options: &PairOptions,
    ) -> Command {
        let mut command = Command::new(&self.path);
        command.args([
            "devices",
            "--wait",
            "--serial",
            left_serial,
            "--second-serial",
            right_serial,
        ]);
        command.args(["--gap", &options.gap.to_string()]);
        add_window_args(&mut command, options.height, options.touch_pointer);
        if options.on_top {
            command.arg("--on-top");
        }
        if options.second_round {
            command.arg("--second-round");
        }
        if let Some(scale) = options.second_scale_permille {
            command.args([
                "--second-scale",
                &format!("{:.3}", f32::from(scale) / 1000.0),
            ]);
        }
        if !options.android_title.is_empty() {
            command.args(["--android-title", &options.android_title]);
        }
        if !options.iphone_title.is_empty() {
            command.args(["--iphone-title", &options.iphone_title]);
        }
        command
    }

    pub fn path(&self) -> &std::path::Path {
        &self.path
    }

    /// Runs dmb with these arguments in this terminal, for `twin iphone`,
    /// with the adb `twin --adb` picks, as for Twin's own mirrors
    pub fn run(&self, args: &[String], adb: Option<PathBuf>) -> Result<std::process::ExitStatus> {
        let adb = crate::adb::Adb::resolve(adb).ok();
        self.run_command(args, adb.as_ref().map(|adb| adb.path()))
            .status()
            .context("running dmb")
    }

    fn run_command(&self, args: &[String], adb: Option<&std::path::Path>) -> Command {
        let mut command = Command::new(&self.path);
        command.args(args);
        if let Some(adb) = adb {
            command.env("ADB", adb);
        }
        command
    }

    /// Shows or hides one phone of the Twin pair showing iPhone `udid`
    /// (`pane` is "android" or "iphone"); Twin closes when both are hidden.
    pub fn set_pane(&self, udid: &str, pane: &str, visible: bool) -> Result<()> {
        let status = Command::new(&self.path)
            .args([
                "pane",
                pane,
                if visible { "show" } else { "hide" },
                "--udid",
                udid,
            ])
            .stdin(Stdio::null())
            .status()
            .context("running dmb pane")?;
        if !status.success() {
            bail!("dmb pane exited with {status}");
        }
        Ok(())
    }

    /// This Android phone alone in Twin Mirror, through its scrcpy client;
    /// the window as for the side by side one
    pub fn spawn_android(&self, serial: &str, options: &PairOptions) -> Result<Child> {
        Self::spawn(self.android_command(serial, options))
    }

    fn android_command(&self, serial: &str, options: &PairOptions) -> Command {
        let mut command = Command::new(&self.path);
        command.args(["android", "--wait", "--serial", serial]);
        add_window_args(&mut command, options.height, options.touch_pointer);
        if options.on_top {
            command.arg("--on-top");
        }
        if options.round {
            command.arg("--round");
        }
        if !options.android_title.is_empty() {
            command.args(["--android-title", &options.android_title]);
        }
        command
    }

    fn spawn(mut command: Command) -> Result<Child> {
        // Twin Mirror's scrcpy client talks to the same adb as the app
        if let Ok(adb) = crate::adb::Adb::resolve(None) {
            command.env("ADB", adb.path());
        }
        command
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .context("starting dmb")
    }

    /// Launches Twin Mirror's docked System Settings permission companion
    /// (`downloads`, `local-network`, or `camera`).
    pub fn open_permission_guide(&self, kind: &str, open_settings_only: bool) -> Result<()> {
        let mut args = vec!["permission".to_string(), kind.to_string()];
        if open_settings_only {
            args.push("--open-settings-only".to_string());
        }
        let mut command = self.run_command(&args, None);
        command
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .context("starting dmb permission guide")?;
        Ok(())
    }
}

/// Reads `~/.local/state/twin/permissions.json` written by `Twin Mirror` so
/// `twin-app` can reflect Downloads folder access without triggering a TCC
/// prompt under `Twin.app`.
pub fn read_downloads_permission_state() -> Option<bool> {
    let home = std::env::var_os("HOME")?;
    let path = PathBuf::from(home).join(".local/state/twin/permissions.json");
    let text = std::fs::read_to_string(path).ok()?;
    parse_downloads_permission_json(&text)
}

fn parse_downloads_permission_json(text: &str) -> Option<bool> {
    #[derive(Deserialize)]
    struct State {
        #[serde(rename = "downloadsGranted")]
        downloads_granted: Option<bool>,
    }
    serde_json::from_str::<State>(text).ok()?.downloads_granted
}

/// The side by side window, as Twin's Settings set it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairOptions {
    pub height: u32,
    pub gap: u32,
    pub android_title: String,
    pub iphone_title: String,
    pub touch_pointer: bool,
    /// Keep the window above other windows
    pub on_top: bool,
    /// Circular frame for round Wear OS watches
    pub round: bool,
    /// Circular frame for the right pane in a side-by-side pair (e.g. a watch)
    pub second_round: bool,
    /// Relative long-side scale of the right pane in thousandths (e.g. 408 = 0.408)
    pub second_scale_permille: Option<u16>,
}

fn add_window_args(command: &mut Command, height: u32, touch_pointer: bool) {
    if height > 0 {
        command.args(["--height", &height.to_string()]);
    }
    if !touch_pointer {
        command.args(["--cursor", "system"]);
    }
}

/// `TWIN_DMB` as a path; set but empty counts as unset
fn dmb_override(value: Option<std::ffi::OsString>) -> Option<PathBuf> {
    value.filter(|value| !value.is_empty()).map(PathBuf::from)
}

pub fn parse_status(json: &str) -> Result<Vec<Iphone>> {
    Ok(serde_json::from_str::<Status>(json)
        .context("reading dmb status")?
        .devices)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn passes_the_resolved_adb_to_dmb() {
        let dmb = Dmb {
            path: PathBuf::from("dmb"),
        };
        let command = dmb.run_command(
            &["devices".into()],
            Some(std::path::Path::new("/opt/twin/adb")),
        );

        assert!(
            command
                .get_envs()
                .any(|(key, value)| key == "ADB" && value == Some("/opt/twin/adb".as_ref()))
        );
    }

    #[test]
    fn ignores_an_empty_twin_dmb() {
        assert_eq!(dmb_override(Some("".into())), None);
        assert_eq!(dmb_override(None), None);
        assert_eq!(
            dmb_override(Some("/tmp/dmb".into())),
            Some(PathBuf::from("/tmp/dmb"))
        );
    }

    #[test]
    fn parses_downloads_permission_state_json() {
        assert_eq!(
            parse_downloads_permission_json(r#"{"downloadsGranted": true}"#),
            Some(true)
        );
        assert_eq!(
            parse_downloads_permission_json(r#"{"downloadsGranted": false}"#),
            Some(false)
        );
        assert_eq!(parse_downloads_permission_json(r#"{}"#), None);
        assert_eq!(parse_downloads_permission_json("not json"), None);
    }

    #[test]
    fn passes_round_flag_for_watch_mirror() {
        let dmb = Dmb {
            path: PathBuf::from("dmb"),
        };
        let mut options = PairOptions {
            height: 400,
            gap: 12,
            android_title: "Pixel Watch 3".into(),
            iphone_title: String::new(),
            touch_pointer: true,
            on_top: false,
            round: true,
            second_round: false,
            second_scale_permille: None,
        };
        let watch_args: Vec<_> = dmb
            .android_command("192.168.1.44:37123", &options)
            .get_args()
            .map(|arg| arg.to_string_lossy().into_owned())
            .collect();
        assert!(watch_args.contains(&"--round".to_string()));

        options.round = false;
        let phone_args: Vec<_> = dmb
            .android_command("5C020DLCH0007Q", &options)
            .get_args()
            .map(|arg| arg.to_string_lossy().into_owned())
            .collect();
        assert!(!phone_args.contains(&"--round".to_string()));

        options.height = 980;
        options.android_title = "Pixel 10 Pro".into();
        options.iphone_title = "Pixel Watch 3".into();
        options.second_round = true;
        options.second_scale_permille = Some(408);
        let pair_args: Vec<_> = dmb
            .android_pair_command("5C020DLCH0007Q", "127.0.0.1:46646", &options)
            .get_args()
            .map(|arg| arg.to_string_lossy().into_owned())
            .collect();
        assert!(pair_args.contains(&"--second-serial".to_string()));
        assert!(pair_args.contains(&"--second-round".to_string()));
        assert!(pair_args.contains(&"--second-scale".to_string()));
        assert!(pair_args.contains(&"0.408".to_string()));
    }

    #[test]
    fn reads_dmb_status() {
        let json = r#"{"devices": [{"mirroring": false, "model": "iPhone Air",
            "name": "Test iPhone", "productType": "iPhone18,4", "udid": "00008150-AAAA"}]}"#;
        assert_eq!(
            parse_status(json).unwrap(),
            vec![Iphone {
                udid: "00008150-AAAA".into(),
                name: "Test iPhone".into(),
                model: "iPhone Air".into(),
                os_version: String::new(),
            }]
        );
    }
}
