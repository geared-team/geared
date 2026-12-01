//! geared hook --agent claude_code|codex --server URL [--team NAME] [--token TOKEN]
//!     Reads a hook event on stdin, keeps only the fields that Geared uses
//!     and queues them. Always exits 0, so the agent never sees an error.
//! geared sync
//!     Sends the queued events to the server, with retries.
//! geared status
//!     Shows the queued and failed events and the last error.

use std::io::Read;
use std::process::{Command, Stdio};

fn arg(args: &[String], name: &str) -> Option<String> {
    args.iter()
        .position(|a| a == name)
        .and_then(|i| args.get(i + 1))
        .cloned()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let home = geared::home();

    match args.get(1).map(String::as_str) {
        Some("hook") => {
            let opts = geared::HookOptions {
                agent: arg(&args, "--agent").unwrap_or_default(),
                server: arg(&args, "--server").unwrap_or_default(),
                team: arg(&args, "--team").filter(|t| !t.is_empty()),
                token: arg(&args, "--token").filter(|t| !t.is_empty()),
                user_home: geared::user_home(),
            };
            let mut input = String::new();
            let _ = std::io::stdin()
                .take(4 * 1024 * 1024)
                .read_to_string(&mut input);
            if let Ok(Some(_)) = geared::queue_event(&home, &input, &opts) {
                start_sync();
            }
        }
        Some("sync") => match geared::sync(&home, &geared::SyncOptions::default()) {
            Ok(r) => println!("sent {}, rejected {}, left {}", r.sent, r.rejected, r.left),
            Err(e) => {
                eprintln!("geared: {e}");
                std::process::exit(1);
            }
        },
        Some("status") => {
            let (queued, failed, last) = geared::status(&home);
            println!("queued: {queued}\nfailed: {failed}");
            if let Some(last) = last {
                println!("last error: {last}");
            }
        }
        _ => {
            eprintln!("usage: geared hook --agent AGENT --server URL [--team NAME] [--token TOKEN] | geared sync | geared status");
            std::process::exit(2);
        }
    }
}

/// Starts `geared sync` in its own process group, with no shared input or
/// output, so the agent does not wait for it and does not stop it.
fn start_sync() {
    let Ok(exe) = std::env::current_exe() else {
        return;
    };
    let mut cmd = Command::new(exe);
    cmd.arg("sync")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    detach(&mut cmd);
    let _ = cmd.spawn();
}

#[cfg(unix)]
fn detach(cmd: &mut Command) {
    use std::os::unix::process::CommandExt;
    cmd.process_group(0);
}

#[cfg(windows)]
fn detach(cmd: &mut Command) {
    use std::os::windows::process::CommandExt;
    const DETACHED_PROCESS: u32 = 0x0000_0008;
    const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
    cmd.creation_flags(DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP);
}
