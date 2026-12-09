//! `twin shot` and `twin record`: capture through an open Twin Mirror window.
//!
//! Each mirror window listens on `~/.local/state/twin/capture-<pid>.sock`
//! and answers one request line with one reply line: `ok …` or `error …`.

use std::path::{Path, PathBuf};

use anyhow::{Result, bail};
use clap::ValueEnum;

#[derive(Debug, Clone, Copy, PartialEq, Eq, ValueEnum)]
pub enum Target {
    Both,
    #[value(alias = "pixel")]
    Android,
    Watch,
    #[value(alias = "ios")]
    Iphone,
}

impl Target {
    fn word(self) -> &'static str {
        match self {
            Target::Both => "both",
            Target::Android => "android",
            Target::Watch => "watch",
            Target::Iphone => "iphone",
        }
    }

    /// Whether a window showing `phones` (from its `hello`) has this target
    fn fits(self, phones: &[String]) -> bool {
        match self {
            Target::Both => !phones.is_empty(),
            Target::Watch => phones
                .iter()
                .any(|phone| phone == "iphone" || phone == "android"),
            side => phones.iter().any(|phone| phone == side.word()),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, ValueEnum)]
pub enum RecordAction {
    Start,
    Stop,
}

pub(crate) fn socket_folder() -> Option<PathBuf> {
    std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".local/state/twin"))
}

/// Capture sockets in `folder`, newest first
pub(crate) fn sockets(folder: &Path) -> Vec<PathBuf> {
    let Ok(entries) = std::fs::read_dir(folder) else {
        return Vec::new();
    };
    let mut found: Vec<(PathBuf, std::time::SystemTime)> = entries
        .flatten()
        .filter(|entry| {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            name.starts_with("capture-") && name.ends_with(".sock")
        })
        .map(|entry| {
            let modified = entry
                .metadata()
                .and_then(|meta| meta.modified())
                .unwrap_or(std::time::UNIX_EPOCH);
            (entry.path(), modified)
        })
        .collect();
    found.sort_by_key(|a| std::cmp::Reverse(a.1));
    found.into_iter().map(|(path, _)| path).collect()
}

/// Parses a reply line: the text after `ok`, or the error after `error`
pub(crate) fn parse_reply(line: &str) -> Result<String> {
    let line = line.trim_end();
    if let Some(rest) = line.strip_prefix("ok") {
        return Ok(rest.trim_start().to_string());
    }
    if let Some(rest) = line.strip_prefix("error") {
        bail!("{}", rest.trim_start());
    }
    if line.is_empty() {
        bail!("Twin Mirror closed the connection without answering");
    }
    bail!("unexpected answer from Twin Mirror: {line}");
}

#[cfg(unix)]
pub(crate) fn request(
    socket: &Path,
    line: &str,
    timeout: std::time::Duration,
) -> std::io::Result<String> {
    use std::io::{BufRead, BufReader, Write};
    use std::os::unix::net::UnixStream;

    let mut stream = UnixStream::connect(socket)?;
    stream.set_read_timeout(Some(timeout))?;
    stream.set_write_timeout(Some(std::time::Duration::from_secs(5)))?;
    stream.write_all(format!("{line}\n").as_bytes())?;
    let mut reply = String::new();
    BufReader::new(stream).read_line(&mut reply)?;
    Ok(reply)
}

#[cfg(not(unix))]
pub(crate) fn request(_: &Path, _: &str, _: std::time::Duration) -> std::io::Result<String> {
    Err(std::io::Error::other("capture needs Twin Mirror on macOS"))
}

/// A live window and the phones it shows
struct Window {
    socket: PathBuf,
    phones: Vec<String>,
}

/// The open mirror windows, newest first. Sockets left by a window that is
/// gone are removed.
fn windows() -> Vec<Window> {
    let Some(folder) = socket_folder() else {
        return Vec::new();
    };
    let mut live = Vec::new();
    for socket in sockets(&folder) {
        match request(&socket, "hello", std::time::Duration::from_secs(3)) {
            Ok(reply) => {
                if let Ok(phones) = parse_reply(&reply) {
                    let phones = phones
                        .split(',')
                        .filter(|p| !p.is_empty())
                        .map(str::to_string)
                        .collect();
                    live.push(Window { socket, phones });
                }
            }
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::ConnectionRefused | std::io::ErrorKind::NotFound
                ) =>
            {
                let _ = std::fs::remove_file(&socket);
            }
            Err(_) => {}
        }
    }
    live
}

fn no_window(target: Option<Target>) -> anyhow::Error {
    match target {
        Some(Target::Android) => anyhow::anyhow!("no Twin Mirror window shows an Android phone"),
        Some(Target::Watch) => anyhow::anyhow!("no Twin Mirror window shows a Wear OS watch"),
        Some(Target::Iphone) => anyhow::anyhow!("no Twin Mirror window shows an iPhone"),
        _ => anyhow::anyhow!(
            "no Twin Mirror window is open: start one with `twin iphone mirror` or from the Twin menu"
        ),
    }
}

/// Resolves `Target::Watch` to the actual mirror window and pane side (`android` or `iphone`).
fn resolve_watch_window() -> Result<(PathBuf, &'static str)> {
    for window in crate::agent::live_windows() {
        if let Some(dev) = window.devices.iter().find(|d| d.is_watch) {
            let side = if dev.side == "android" {
                "android"
            } else {
                "iphone"
            };
            return Ok((window.socket, side));
        }
    }
    Err(no_window(Some(Target::Watch)))
}

/// The newest window that shows `target`
fn window_for(target: Option<Target>) -> Result<Window> {
    windows()
        .into_iter()
        .find(|window| target.unwrap_or(Target::Both).fits(&window.phones))
        .ok_or_else(|| no_window(target))
}

fn with_target(verb: &str, target: Option<Target>) -> String {
    match target {
        Some(target) => format!("{verb} {}", target.word()),
        None => verb.to_string(),
    }
}

/// Encoding a long recording can take a while after stop
const ANSWER_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(75);

/// `twin shot [target]`: prints the saved PNG's path
pub fn shot(target: Option<Target>) -> Result<()> {
    let (socket, cmd) = if target == Some(Target::Watch) {
        let (socket, side) = resolve_watch_window()?;
        (socket, format!("shot {side}"))
    } else {
        let window = window_for(target)?;
        (window.socket, with_target("shot", target))
    };
    let path = parse_reply(&request(&socket, &cmd, ANSWER_TIMEOUT)?)?;
    println!("{path}");
    Ok(())
}

/// `twin record start|stop [target]`: start prints what records, stop the
/// saved MP4's path
pub fn record(action: RecordAction, target: Option<Target>) -> Result<()> {
    match action {
        RecordAction::Start => {
            let (socket, cmd) = if target == Some(Target::Watch) {
                let (socket, side) = resolve_watch_window()?;
                (socket, format!("record start {side}"))
            } else {
                let window = window_for(target)?;
                (window.socket, with_target("record start", target))
            };
            let answer = parse_reply(&request(&socket, &cmd, ANSWER_TIMEOUT)?)?;
            println!("{answer}");
            Ok(())
        }
        RecordAction::Stop => {
            // Stop whichever window records; with a target, only one showing it
            let candidates: Vec<PathBuf> = if target == Some(Target::Watch) {
                vec![resolve_watch_window()?.0]
            } else {
                windows()
                    .into_iter()
                    .filter(|window| target.unwrap_or(Target::Both).fits(&window.phones))
                    .map(|window| window.socket)
                    .collect()
            };
            if candidates.is_empty() {
                return Err(no_window(target));
            }
            let mut last_error = None;
            for socket in candidates {
                match request(&socket, "record stop", ANSWER_TIMEOUT)
                    .map_err(anyhow::Error::from)
                    .and_then(|reply| parse_reply(&reply))
                {
                    Ok(path) => {
                        println!("{path}");
                        return Ok(());
                    }
                    Err(error) => last_error = Some(error),
                }
            }
            Err(last_error.unwrap_or_else(|| anyhow::anyhow!("Nothing is recording")))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replies_parse_to_paths_or_errors() {
        assert_eq!(
            parse_reply("ok /Users/me/Downloads/qa/a.png\n").unwrap(),
            "/Users/me/Downloads/qa/a.png"
        );
        assert_eq!(parse_reply("ok android,iphone").unwrap(), "android,iphone");
        assert_eq!(parse_reply("ok").unwrap(), "");
        assert_eq!(
            parse_reply("error Nothing is recording")
                .unwrap_err()
                .to_string(),
            "Nothing is recording"
        );
        assert!(parse_reply("").is_err());
    }

    #[test]
    fn targets_fit_the_windows_that_show_them() {
        let both = vec!["android".to_string(), "iphone".to_string()];
        let iphone = vec!["iphone".to_string()];
        assert!(Target::Both.fits(&iphone));
        assert!(!Target::Both.fits(&[]));
        assert!(Target::Android.fits(&both));
        assert!(!Target::Android.fits(&iphone));
        assert_eq!(Target::from_str("pixel", true).unwrap(), Target::Android);
    }

    #[cfg(unix)]
    #[test]
    fn talks_to_a_window_and_drops_stale_sockets() {
        use std::io::{BufRead, BufReader, Write};
        use std::os::unix::net::UnixListener;

        let folder = std::env::temp_dir().join(format!("twin-capture-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let stale = folder.join("capture-1.sock");
        drop(UnixListener::bind(&stale).unwrap());
        assert!(stale.exists());
        let live = folder.join("capture-2.sock");
        let listener = UnixListener::bind(&live).unwrap();
        let server = std::thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut line = String::new();
            BufReader::new(&stream).read_line(&mut line).unwrap();
            assert_eq!(line, "shot iphone\n");
            (&stream).write_all(b"ok /tmp/a.png\n").unwrap();
        });
        assert_eq!(sockets(&folder).len(), 2);
        let reply = request(&live, "shot iphone", std::time::Duration::from_secs(5)).unwrap();
        assert_eq!(parse_reply(&reply).unwrap(), "/tmp/a.png");
        server.join().unwrap();
        let refused = request(&stale, "hello", std::time::Duration::from_secs(1)).unwrap_err();
        assert_eq!(refused.kind(), std::io::ErrorKind::ConnectionRefused);
        let _ = std::fs::remove_dir_all(&folder);
    }
}
