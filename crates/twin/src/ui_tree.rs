//! `twin ui`: unified UI hierarchy inspection for Android, Wear OS, and iPhone.
//!
//! - Android / Wear OS: runs `adb -s <serial> exec-out uiautomator dump /dev/tty`
//!   and converts the XML hierarchy into a compact flat JSON list matching
//!   Android CLI's layout model (`text`, `contentDesc`, `resourceId`, `class`,
//!   `interactions`, `state`, `bounds`, `center`, plus normalized `tap` coords).
//! - iPhone: delegates to Twin's `dmb ui --json` (CoreDevice AX audit daemon).
//! - Supports `--diff` to return only elements that changed since the last call.

use std::collections::HashSet;
use std::path::PathBuf;
use std::process::{Command, Stdio};

use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use twin_core::adb::{Adb, DeviceState};
use twin_core::dmb::Dmb;

use crate::agent;
use crate::capture;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct UiElement {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(rename = "contentDesc", skip_serializing_if = "Option::is_none")]
    pub content_desc: Option<String>,
    #[serde(rename = "resourceId", skip_serializing_if = "Option::is_none")]
    pub resource_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub class: Option<String>,
    #[serde(skip_serializing_if = "Vec::is_empty", default)]
    pub interactions: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty", default)]
    pub state: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub bounds: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub center: Option<[i32; 2]>,
    /// Normalized 0..1 center coordinates ready for `twin tap`
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tap: Option<[f64; 2]>,
}

/// Runs `twin ui [target] [--json] [--diff] [--all]`
pub fn run(
    target: Option<&str>,
    json: bool,
    diff: bool,
    all: bool,
    adb_override: Option<PathBuf>,
) -> Result<()> {
    let resolved = resolve_ui_target(target, adb_override.clone())?;
    let (cache_key, elements) = match resolved {
        UiTarget::Android { serial, label } => {
            let adb = Adb::resolve(adb_override)?;
            let xml = dump_android_xml(&adb, &serial)?;
            let elems = parse_android_hierarchy(&xml, !all);
            (format!("android-{label}"), elems)
        }
        UiTarget::Iphone { udid } => {
            let elems = dump_iphone_ui(udid.as_deref(), adb_override)?;
            (
                format!("iphone-{}", udid.as_deref().unwrap_or("default")),
                elems,
            )
        }
    };

    let output = if diff {
        let previous = load_cached(&cache_key).unwrap_or_default();
        save_cached(&cache_key, &elements);
        diff_elements(&previous, &elements)
    } else {
        save_cached(&cache_key, &elements);
        elements
    };

    if json {
        println!("{}", serde_json::to_string_pretty(&output)?);
    } else if output.is_empty() {
        println!(
            "{}",
            if diff {
                "no UI changes since last check"
            } else {
                "no UI elements found"
            }
        );
    } else {
        for elem in &output {
            println!("{}", format_element_line(elem));
        }
    }
    Ok(())
}

enum UiTarget {
    Android { serial: String, label: String },
    Iphone { udid: Option<String> },
}

fn resolve_ui_target(target: Option<&str>, adb_override: Option<PathBuf>) -> Result<UiTarget> {
    let windows = agent::live_windows();
    let requested = target.map(str::to_lowercase);

    // Try matching an open Twin Mirror window first
    for window in &windows {
        for dev in &window.devices {
            let matches = match requested.as_deref() {
                None => window.devices.len() == 1 || dev.kind == "android",
                Some("watch") => dev.is_watch,
                Some("android" | "pixel") => dev.kind == "android",
                Some("iphone" | "ios") => dev.kind == "iphone",
                Some(other) => {
                    dev.title.to_lowercase() == other
                        || dev.id.as_deref().map(str::to_lowercase).as_deref() == Some(other)
                }
            };
            if matches {
                if dev.kind == "iphone" {
                    return Ok(UiTarget::Iphone {
                        udid: dev.id.clone(),
                    });
                }
                if let Some(serial) = dev.id.clone() {
                    return Ok(UiTarget::Android {
                        serial,
                        label: dev.kind.clone(),
                    });
                }
            }
        }
    }

    // Fallback when no mirror window is open or target wasn't mirrored
    if matches!(requested.as_deref(), Some("iphone" | "ios")) {
        return Ok(UiTarget::Iphone { udid: None });
    }

    let adb = Adb::resolve(adb_override)?;
    let devices = adb.devices()?;
    let ready: Vec<_> = devices
        .into_iter()
        .filter(|d| d.state == DeviceState::Device)
        .collect();
    if let Some(sel) = requested.as_deref() {
        if let Some(found) = ready.iter().find(|d| d.serial.to_lowercase() == sel) {
            return Ok(UiTarget::Android {
                serial: found.serial.clone(),
                label: sel.to_string(),
            });
        }
        if sel == "watch" {
            if let Some(watch) = ready.iter().find(|d| {
                adb.android_device_meta(&d.serial)
                    .map(|m| m.is_watch)
                    .unwrap_or(false)
            }) {
                return Ok(UiTarget::Android {
                    serial: watch.serial.clone(),
                    label: "watch".to_string(),
                });
            }
            bail!("no connected Wear OS watch found");
        }
        if matches!(sel, "android" | "pixel") {
            if let Some(phone) = ready
                .iter()
                .find(|d| {
                    !adb.android_device_meta(&d.serial)
                        .map(|m| m.is_watch)
                        .unwrap_or(false)
                })
                .or_else(|| ready.first())
            {
                return Ok(UiTarget::Android {
                    serial: phone.serial.clone(),
                    label: "android".to_string(),
                });
            }
            bail!("no connected Android device found");
        }
        bail!("device '{sel}' not found in open Twin Mirror windows or connected ADB devices");
    }

    if let Some(first) = ready.first() {
        return Ok(UiTarget::Android {
            serial: first.serial.clone(),
            label: "android".to_string(),
        });
    }
    bail!("no connected Android device or open Twin Mirror window found")
}

fn dump_android_xml(adb: &Adb, serial: &str) -> Result<String> {
    // Fast path: dump directly to stdout with no temp file on device
    let out = Command::new(adb.path())
        .args(["-s", serial, "exec-out", "uiautomator", "dump", "/dev/tty"])
        .stdin(Stdio::null())
        .output()
        .context("running adb uiautomator dump")?;
    let stdout = String::from_utf8_lossy(&out.stdout);
    if let Some(start) = stdout.find("<?xml") {
        return Ok(stdout[start..].to_string());
    }
    if let Some(start) = stdout.find("<hierarchy") {
        return Ok(stdout[start..].to_string());
    }

    // Fallback for builds where /dev/tty is blocked: dump to /data/local/tmp
    let dump = Command::new(adb.path())
        .args([
            "-s",
            serial,
            "shell",
            "uiautomator dump /data/local/tmp/twin-ui.xml >/dev/null && cat /data/local/tmp/twin-ui.xml && rm -f /data/local/tmp/twin-ui.xml",
        ])
        .stdin(Stdio::null())
        .output()
        .context("running adb uiautomator fallback dump")?;
    let fallback = String::from_utf8_lossy(&dump.stdout);
    if let Some(start) = fallback
        .find("<?xml")
        .or_else(|| fallback.find("<hierarchy"))
    {
        return Ok(fallback[start..].to_string());
    }
    let err = String::from_utf8_lossy(&dump.stderr);
    bail!(
        "uiautomator did not return a UI hierarchy (animation or WebView may be active): {}",
        err.trim()
    )
}

fn dump_iphone_ui(udid: Option<&str>, adb_override: Option<PathBuf>) -> Result<Vec<UiElement>> {
    let dmb = Dmb::resolve().context("iPhone UI inspection needs Twin.app on macOS")?;
    let mut args = vec!["ui".to_string(), "--json".to_string()];
    if let Some(u) = udid {
        args.push("--udid".to_string());
        args.push(u.to_string());
    }
    let mut cmd = Command::new(dmb.path());
    cmd.args(&args).stdin(Stdio::null());
    if let Ok(adb) = Adb::resolve(adb_override) {
        cmd.env("ADB", adb.path());
    }
    let out = cmd.output().context("running dmb ui")?;
    if !out.status.success() {
        let stderr = String::from_utf8_lossy(&out.stderr);
        bail!("dmb ui failed: {}", stderr.trim());
    }
    let raw: Vec<serde_json::Value> =
        serde_json::from_slice(&out.stdout).context("parsing dmb ui JSON")?;
    Ok(raw
        .into_iter()
        .map(|item| {
            let text = item
                .get("label")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(str::to_string);
            let value = item
                .get("value")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(str::to_string);
            let traits = item
                .get("traits")
                .and_then(|v| v.as_array())
                .map(|arr| {
                    arr.iter()
                        .filter_map(|v| v.as_str().map(str::to_string))
                        .collect()
                })
                .unwrap_or_default();
            UiElement {
                text,
                content_desc: value,
                resource_id: item
                    .get("identifier")
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty())
                    .map(str::to_string),
                class: None,
                interactions: traits,
                state: Vec::new(),
                bounds: None,
                center: None,
                tap: None,
            }
        })
        .collect())
}

/// Parses an Android `uiautomator dump` XML string into flat `UiElement`s.
pub fn parse_android_hierarchy(xml: &str, filter_containers: bool) -> Vec<UiElement> {
    let mut raw_nodes = Vec::new();
    let mut max_w = 0i32;
    let mut max_h = 0i32;

    let bytes = xml.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'<'
            && xml[i..].starts_with("<node ")
            && let Some(end_rel) = xml[i..].find('>')
        {
            let tag = &xml[i + 6..i + end_rel];
            let attrs = parse_xml_attrs(tag);
            if let Some(bounds) = attrs.get("bounds").and_then(|b| parse_bounds(b)) {
                max_w = max_w.max(bounds.2);
                max_h = max_h.max(bounds.3);
                raw_nodes.push((attrs, Some(bounds)));
            } else {
                raw_nodes.push((attrs, None));
            }
            i += end_rel + 1;
            continue;
        }
        i += 1;
    }

    let mut elements = Vec::new();
    for (attrs, bounds) in raw_nodes {
        let text = non_empty(attrs.get("text"));
        let content_desc = non_empty(attrs.get("content-desc"));
        let resource_id = non_empty(attrs.get("resource-id"));
        let class = non_empty(attrs.get("class"));

        let mut interactions = Vec::new();
        for (attr, label) in [
            ("clickable", "clickable"),
            ("long-clickable", "long-clickable"),
            ("scrollable", "scrollable"),
            ("checkable", "checkable"),
            ("focusable", "focusable"),
            ("password", "password"),
        ] {
            if attrs.get(attr).map(String::as_str) == Some("true") {
                interactions.push(label.to_string());
            }
        }

        let mut state = Vec::new();
        for (attr, label) in [
            ("checked", "checked"),
            ("focused", "focused"),
            ("selected", "selected"),
        ] {
            if attrs.get(attr).map(String::as_str) == Some("true") {
                state.push(label.to_string());
            }
        }
        if attrs.get("enabled").map(String::as_str) == Some("false") {
            state.push("disabled".to_string());
        }

        if filter_containers
            && text.is_none()
            && content_desc.is_none()
            && resource_id.is_none()
            && interactions.is_empty()
        {
            continue;
        }

        let (bounds_str, center, tap) = match bounds {
            Some((x1, y1, x2, y2)) if x2 > x1 && y2 > y1 => {
                let cx = (x1 + x2) / 2;
                let cy = (y1 + y2) / 2;
                let tap = if max_w > 0 && max_h > 0 {
                    Some([
                        ((f64::from(cx) / f64::from(max_w)) * 1000.0).round() / 1000.0,
                        ((f64::from(cy) / f64::from(max_h)) * 1000.0).round() / 1000.0,
                    ])
                } else {
                    None
                };
                (Some(format!("[{x1},{y1}][{x2},{y2}]")), Some([cx, cy]), tap)
            }
            _ => (None, None, None),
        };

        elements.push(UiElement {
            text,
            content_desc,
            resource_id,
            class,
            interactions,
            state,
            bounds: bounds_str,
            center,
            tap,
        });
    }
    elements
}

fn non_empty(value: Option<&String>) -> Option<String> {
    value
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

fn parse_xml_attrs(tag: &str) -> std::collections::HashMap<String, String> {
    let mut map = std::collections::HashMap::new();
    let bytes = tag.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        while i < bytes.len() && (bytes[i].is_ascii_whitespace() || bytes[i] == b'/') {
            i += 1;
        }
        let key_start = i;
        while i < bytes.len() && bytes[i] != b'=' && !bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        if i >= bytes.len() || bytes[i] != b'=' {
            break;
        }
        let key = &tag[key_start..i];
        i += 1; // skip '='
        if i >= bytes.len() || (bytes[i] != b'"' && bytes[i] != b'\'') {
            break;
        }
        let quote = bytes[i];
        i += 1;
        let val_start = i;
        while i < bytes.len() && bytes[i] != quote {
            i += 1;
        }
        let raw_val = &tag[val_start..i];
        if i < bytes.len() {
            i += 1;
        }
        map.insert(key.to_string(), unescape_xml(raw_val));
    }
    map
}

fn unescape_xml(input: &str) -> String {
    input
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&#10;", "\n")
        .replace("&#13;", "\r")
        .replace("&amp;", "&")
}

/// Parses `[x1,y1][x2,y2]` into `(x1, y1, x2, y2)`
fn parse_bounds(bounds: &str) -> Option<(i32, i32, i32, i32)> {
    let rest = bounds.strip_prefix('[')?;
    let (first, second) = rest.split_once("][")?;
    let second = second.strip_suffix(']')?;
    let (x1, y1) = first.split_once(',')?;
    let (x2, y2) = second.split_once(',')?;
    Some((
        x1.parse().ok()?,
        y1.parse().ok()?,
        x2.parse().ok()?,
        y2.parse().ok()?,
    ))
}

fn format_element_line(elem: &UiElement) -> String {
    let mut parts = Vec::new();
    if let Some(text) = &elem.text {
        parts.push(format!("\"{text}\""));
    }
    if let Some(desc) = &elem.content_desc
        && elem.text.as_deref() != Some(desc.as_str())
    {
        parts.push(format!("desc=\"{desc}\""));
    }
    if let Some(id) = &elem.resource_id {
        let short = id.rsplit('/').next().unwrap_or(id);
        parts.push(format!("#{short}"));
    }
    if !elem.interactions.is_empty() {
        parts.push(format!("[{}]", elem.interactions.join(",")));
    }
    if !elem.state.is_empty() {
        parts.push(format!("({})", elem.state.join(",")));
    }
    if let Some([cx, cy]) = elem.center {
        parts.push(format!("@({cx},{cy})"));
    }
    if parts.is_empty() {
        elem.class.clone().unwrap_or_else(|| "element".to_string())
    } else {
        parts.join(" ")
    }
}

pub fn diff_elements(previous: &[UiElement], current: &[UiElement]) -> Vec<UiElement> {
    let prev_keys: HashSet<String> = previous
        .iter()
        .filter_map(|e| serde_json::to_string(e).ok())
        .collect();
    current
        .iter()
        .filter(|e| {
            serde_json::to_string(e)
                .map(|k| !prev_keys.contains(&k))
                .unwrap_or(true)
        })
        .cloned()
        .collect()
}

fn cache_path(key: &str) -> Option<PathBuf> {
    let safe: String = key
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' {
                c
            } else {
                '_'
            }
        })
        .collect();
    capture::socket_folder().map(|dir| dir.join(format!("ui-last-{safe}.json")))
}

fn load_cached(key: &str) -> Option<Vec<UiElement>> {
    let path = cache_path(key)?;
    let data = std::fs::read(&path).ok()?;
    serde_json::from_slice(&data).ok()
}

fn save_cached(key: &str, elements: &[UiElement]) {
    let Some(path) = cache_path(key) else { return };
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    if let Ok(data) = serde_json::to_vec(elements) {
        let _ = std::fs::write(path, data);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_android_xml_hierarchy_into_elements_with_tap_coords() {
        let xml = r#"<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node index="0" text="" resource-id="" class="android.widget.FrameLayout" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2400]">
    <node index="1" text="Hold to pay" resource-id="to.bitkit:id/pay_btn" class="android.widget.Button" content-desc="Pay &amp; confirm" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="true" password="false" selected="false" bounds="[140,1800][940,2000]" />
  </node>
</hierarchy>"#;

        let elems = parse_android_hierarchy(xml, true);
        assert_eq!(elems.len(), 1);
        let btn = &elems[0];
        assert_eq!(btn.text.as_deref(), Some("Hold to pay"));
        assert_eq!(btn.content_desc.as_deref(), Some("Pay & confirm"));
        assert_eq!(btn.resource_id.as_deref(), Some("to.bitkit:id/pay_btn"));
        assert_eq!(btn.center, Some([540, 1900]));
        assert_eq!(btn.tap, Some([0.5, 0.792]));
        assert!(btn.interactions.contains(&"clickable".to_string()));
        assert!(btn.interactions.contains(&"long-clickable".to_string()));
    }

    #[test]
    fn diff_returns_only_new_or_changed_elements() {
        let a = UiElement {
            text: Some("Balance".into()),
            content_desc: None,
            resource_id: None,
            class: None,
            interactions: vec![],
            state: vec![],
            bounds: Some("[0,0][100,50]".into()),
            center: Some([50, 25]),
            tap: None,
        };
        let b = UiElement {
            text: Some("49 901".into()),
            ..a.clone()
        };
        let b2 = UiElement {
            text: Some("49 899".into()),
            ..a.clone()
        };
        let diff = diff_elements(&[a.clone(), b], &[a, b2.clone()]);
        assert_eq!(diff, vec![b2]);
    }
}
