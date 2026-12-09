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
    pub window_title: String,
    /// The iPhone mirror's window title.
    pub iphone_title: String,
    pub window_width: u32,
    pub window_height: u32,
    pub always_on_top: bool,
    /// Launch scrcpy as a borderless (plain) window with no title bar.
    pub borderless: bool,
    /// Auto-start mirroring when a physical phone connects (never emulators).
    pub auto_mirror: bool,
    /// Mirroring a physical phone with an iPhone also on USB opens both in
    /// one window, `gap` points apart.
    pub side_by_side: bool,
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
    /// The detached window's last position and size in points: x, y of its
    /// top-left corner, then width and height
    pub window_frame: Option<[f32; 4]>,
}

impl Default for Settings {
    fn default() -> Self {
        let defaults = ScrcpyOptions::default();

        Self {
            window_title: defaults.window_title,
            iphone_title: "iPhone".to_string(),
            window_width: defaults.window_width,
            window_height: defaults.window_height,
            always_on_top: true,
            borderless: true,
            auto_mirror: false,
            side_by_side: false,
            gap: 12,
            touch_pointer: true,
            theme: ThemeMode::Auto,
            gradients: true,
            detached: false,
            agent_ui: true,
            window_frame: None,
        }
    }
}

impl Settings {
    pub fn pair_options(&self) -> PairOptions {
        PairOptions {
            height: self.window_height,
            gap: self.gap,
            android_title: self.window_title.clone(),
            iphone_title: self.iphone_title.clone(),
            touch_pointer: self.touch_pointer,
            on_top: self.always_on_top,
            round: false,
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

    pub fn load() -> Self {
        let mut settings: Self = config_path()
            .and_then(|path| fs::read_to_string(path).ok())
            .and_then(|raw| toml::from_str(&raw).ok())
            .unwrap_or_default();
        // 2.1.0 saved its default title, a phone's model, as the Android title
        if settings.window_title == "Pixel 10 Pro" {
            settings.window_title = ScrcpyOptions::default().window_title;
        }
        settings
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
}
