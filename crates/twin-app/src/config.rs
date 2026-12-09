use std::fs;
use std::path::PathBuf;

use serde::{Deserialize, Serialize};
use twin_core::dmb::PairOptions;
use twin_core::scrcpy::ScrcpyOptions;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ThemeMode {
    #[default]
    Auto,
    Day,
    Night,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    /// Android phone mirror title; empty uses the connected device's name.
    pub window_title: String,
    /// Wear OS watch mirror title; empty uses the connected watch's name.
    pub watch_title: String,
    /// The iPhone mirror's window title; empty uses the connected iPhone's name.
    pub iphone_title: String,
    pub window_width: u32,
    pub window_height: u32,
    /// Watch mirror height in points (0 scales proportionally from phone height).
    pub watch_height: u32,
    pub always_on_top: bool,
    /// Launch scrcpy as a borderless (plain) window with no title bar.
    pub borderless: bool,
    /// Auto-start mirroring when a physical phone connects (never emulators).
    pub auto_mirror: bool,
    /// Auto-connect paired wireless Android phones and watches seen via Bonjour.
    pub auto_reconnect: bool,
    /// Mirroring a physical phone with an iPhone (or watch) opens both in
    /// one window, `gap` points apart.
    pub side_by_side: bool,
    /// Include a connected Wear OS watch in Side by side with the Android phone.
    pub watch_side_by_side: bool,
    pub gap: u32,
    /// A round touch pointer over the phones instead of macOS's.
    pub touch_pointer: bool,
    /// Follow the system appearance or force the light/dark app palette.
    pub theme: ThemeMode,
    /// Light the popover surface with gradients and glows; off draws it flat.
    pub gradients: bool,
    /// Twin was last a normal window rather than the menu bar popover, so it
    /// opens as one again
    pub detached: bool,
    /// `twin iphone ui` may list what is on the iPhone's screen
    pub agent_ui: bool,
    /// Agents may send tap/swipe/type/button input through Twin Mirror (on by default)
    pub agent_input: bool,
    /// The detached window's last position and size in points: x, y of its
    /// top-left corner, then width and height
    pub window_frame: Option<[f32; 4]>,
}

impl Default for Settings {
    fn default() -> Self {
        let defaults = ScrcpyOptions::default();

        Self {
            window_title: String::new(),
            watch_title: String::new(),
            iphone_title: String::new(),
            window_width: defaults.window_width,
            window_height: defaults.window_height,
            watch_height: 400,
            always_on_top: true,
            borderless: true,
            auto_mirror: false,
            auto_reconnect: true,
            side_by_side: false,
            watch_side_by_side: true,
            gap: 12,
            touch_pointer: true,
            theme: ThemeMode::Auto,
            gradients: true,
            detached: false,
            agent_ui: true,
            agent_input: true,
            window_frame: None,
        }
    }
}

/// Uses the custom setting title when non-empty, otherwise the device's own name.
pub fn resolved_title(configured: &str, device_name: &str) -> String {
    let configured = configured.trim();
    if configured.is_empty() {
        device_name.to_string()
    } else {
        configured.to_string()
    }
}

impl Settings {
    pub fn effective_watch_height(&self) -> u32 {
        if self.watch_height > 0 {
            self.watch_height
        } else {
            let phone_height = if self.window_height > 0 {
                self.window_height
            } else {
                980
            };
            ((phone_height as f32 * 0.4).round() as u32).clamp(320, 440)
        }
    }

    /// Relative long-side scale of the watch inside a Phone + Watch Side by side window.
    pub fn watch_pair_scale_permille(&self) -> u16 {
        let phone_height = if self.window_height > 0 {
            self.window_height
        } else {
            980
        };
        let ratio = (self.effective_watch_height() as f32 / phone_height as f32).clamp(0.25, 0.75);
        (ratio * 1000.0).round() as u16
    }

    pub fn pair_options(&self) -> PairOptions {
        PairOptions {
            height: self.window_height,
            gap: self.gap,
            android_title: self.window_title.clone(),
            iphone_title: self.iphone_title.clone(),
            touch_pointer: self.touch_pointer,
            on_top: self.always_on_top,
            round: false,
            second_round: false,
            second_scale_permille: None,
        }
    }

    pub fn watch_pair_options(&self) -> PairOptions {
        PairOptions {
            height: self.window_height,
            gap: self.gap,
            android_title: self.window_title.clone(),
            iphone_title: self.watch_title.clone(),
            touch_pointer: self.touch_pointer,
            on_top: self.always_on_top,
            round: false,
            second_round: true,
            second_scale_permille: Some(self.watch_pair_scale_permille()),
        }
    }

    pub fn scrcpy_options(&self) -> ScrcpyOptions {
        ScrcpyOptions {
            borderless: self.borderless,
            always_on_top: self.always_on_top,
            window_title: self.window_title.clone(),
            window_width: self.window_width,
            window_height: self.window_height,
            touch_pointer: self.touch_pointer,
            ..ScrcpyOptions::default()
        }
    }

    fn parse_config(raw: &str) -> Self {
        let legacy_titles = toml::from_str::<toml::Table>(raw)
            .map(|table| !table.contains_key("watch_title"))
            .unwrap_or(false);
        let mut settings: Self = toml::from_str(raw).unwrap_or_default();
        if legacy_titles {
            // Older versions saved fixed defaults ("Pixel 10 Pro", "Android", "iPhone");
            // empty now uses each device's connected name. Once saved with watch_title,
            // any explicit title the user enters (including "Android" or "iPhone") persists.
            if matches!(settings.window_title.as_str(), "Pixel 10 Pro" | "Android") {
                settings.window_title.clear();
            }
            if settings.iphone_title == "iPhone" {
                settings.iphone_title.clear();
            }
        }
        settings
    }

    pub fn load() -> Self {
        config_path()
            .and_then(|path| fs::read_to_string(path).ok())
            .map(|raw| Self::parse_config(&raw))
            .unwrap_or_default()
    }

    pub fn save(&self) {
        let Some(path) = config_path() else {
            return;
        };

        if let Some(dir) = path.parent() {
            let _ = fs::create_dir_all(dir);
        }

        if let Ok(raw) = toml::to_string_pretty(self) {
            let _ = write_atomically(&path, &raw);
        }
    }
}

/// Writes beside `path`, then renames over it, so a reader (dmb checking
/// `agent_ui`, or the next launch) never sees a half-written file
fn write_atomically(path: &std::path::Path, raw: &str) -> std::io::Result<()> {
    let temp = path.with_extension(format!("toml.{}.tmp", std::process::id()));
    fs::write(&temp, raw)?;
    fs::rename(&temp, path).inspect_err(|_| {
        let _ = fs::remove_file(&temp);
    })
}

fn config_path() -> Option<PathBuf> {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".config")))?;

    let path = base.join("twin").join("config.toml");
    // Twin was awb up to 2.1: its settings carry over on the first run
    let legacy = base.join("awb").join("config.toml");
    if !path.exists() && legacy.exists() {
        let _ = fs::create_dir_all(base.join("twin"));
        let _ = fs::copy(&legacy, &path);
    }
    Some(path)
}

#[cfg(test)]
mod tests {
    #[test]
    fn atomic_write_replaces_the_file_and_leaves_no_temp() {
        let dir = std::env::temp_dir().join(format!("twin-config-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("config.toml");
        fs::write(&path, "agent_ui = true\n").unwrap();
        super::write_atomically(&path, "agent_ui = false\n").unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "agent_ui = false\n");
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        fs::remove_dir_all(&dir).unwrap();
    }

    use super::*;

    #[test]
    fn defaults_to_automatic_theme() {
        assert_eq!(Settings::default().theme, ThemeMode::Auto);
    }

    #[test]
    fn old_configs_without_theme_migrate_to_auto() {
        let settings: Settings = toml::from_str(
            r#"
window_title = "Phone"
window_width = 480
window_height = 1071
always_on_top = true
borderless = true
auto_mirror = false
"#,
        )
        .expect("legacy settings should deserialize");

        assert_eq!(settings.theme, ThemeMode::Auto);
        assert!(settings.gradients);
    }

    #[test]
    fn theme_modes_use_stable_lowercase_values() {
        let settings = Settings {
            theme: ThemeMode::Day,
            ..Settings::default()
        };

        let raw = toml::to_string(&settings).expect("settings serialize");
        assert!(raw.contains("theme = \"day\""));
    }

    #[test]
    fn empty_titles_resolve_to_connected_device_name_and_watch_scale_follows_heights() {
        assert_eq!(resolved_title("", "Pixel Watch 3"), "Pixel Watch 3");
        assert_eq!(resolved_title("   ", "Pixel 10 Pro"), "Pixel 10 Pro");
        assert_eq!(resolved_title("Work Phone", "Pixel 10 Pro"), "Work Phone");

        let settings = Settings {
            window_height: 980,
            watch_height: 400,
            ..Settings::default()
        };
        assert_eq!(settings.watch_pair_scale_permille(), 408);
        assert!(settings.watch_side_by_side);
    }

    #[test]
    fn explicit_android_and_iphone_titles_persist_after_watch_title_schema() {
        let legacy = Settings::parse_config(
            r#"
window_title = "Android"
iphone_title = "iPhone"
"#,
        );
        assert_eq!(legacy.window_title, "");
        assert_eq!(legacy.iphone_title, "");

        let current = Settings::parse_config(
            r#"
window_title = "Android"
watch_title = "Watch"
iphone_title = "iPhone"
"#,
        );
        assert_eq!(current.window_title, "Android");
        assert_eq!(current.watch_title, "Watch");
        assert_eq!(current.iphone_title, "iPhone");
    }
}
