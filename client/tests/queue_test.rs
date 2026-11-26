use geared::{queue_event, status, sync, HookOptions, SyncOptions};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::path::PathBuf;
use std::sync::mpsc;
use std::thread;
use std::time::Duration;

fn temp_home(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("geared-test-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

/// An HTTP server that answers each request with the next status in
/// `statuses` and reports the request head and body.
fn server(statuses: Vec<u16>) -> (String, mpsc::Receiver<(String, String)>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        for status in statuses {
            let (stream, _) = listener.accept().unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut head = String::new();
            let mut length = 0;
            loop {
                let mut line = String::new();
                reader.read_line(&mut line).unwrap();
                if line.to_lowercase().starts_with("content-length:") {
                    length = line[15..].trim().parse().unwrap();
                }
                if line == "\r\n" {
                    break;
                }
                head.push_str(&line);
            }
            let mut body = vec![0; length];
            reader.read_exact(&mut body).unwrap();
            tx.send((head, String::from_utf8(body).unwrap())).unwrap();
            let mut stream = stream;
            write!(
                stream,
                "HTTP/1.1 {status} X\r\ncontent-length: 2\r\nconnection: close\r\n\r\n{{}}"
            )
            .unwrap();
        }
    });
    (url, rx)
}

fn fast() -> SyncOptions {
    SyncOptions {
        budget: Duration::from_millis(300),
        first_wait: Duration::from_millis(20),
        max_wait: Duration::from_millis(40),
        timeout: Duration::from_secs(2),
    }
}

fn event(command: &str) -> String {
    serde_json::json!({
        "session_id": "s1",
        "hook_event_name": "PostToolUse",
        "tool_use_id": "toolu_1",
        "cwd": std::env::temp_dir(),
        "tool_input": { "command": command },
        "tool_response": { "stdout": "[main a07bb86] x" }
    })
    .to_string()
}

fn opts(server: &str) -> HookOptions {
    HookOptions {
        agent: "claude_code".into(),
        server: server.into(),
        team: Some("platform".into()),
        token: Some("gt_abc".into()),
    }
}

fn read(path: PathBuf) -> serde_json::Value {
    let entry: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
    entry["body"].clone()
}

#[test]
fn sends_other_tool_calls_and_prompts_as_sizes_only() {
    let home = temp_home("filter");
    assert!(queue_event(&home, "not json", &opts("http://x"))
        .unwrap()
        .is_none());

    // A commit keeps its output, so the server can read the SHA.
    let commit = read(
        queue_event(&home, &event("git commit -m x"), &opts("http://x"))
            .unwrap()
            .unwrap(),
    );
    assert!(commit.to_string().contains("a07bb86"));

    // Any other command keeps only the tool name and sizes.
    let mut cat: serde_json::Value = serde_json::from_str(&event("cat secrets.txt")).unwrap();
    cat["tool_name"] = "Bash".into();
    let other = read(
        queue_event(&home, &cat.to_string(), &opts("http://x"))
            .unwrap()
            .unwrap(),
    );
    assert_eq!(other["tool_name"], "Bash");
    assert_eq!(
        other["tool_result_bytes"],
        cat["tool_response"].to_string().len()
    );
    assert!(!other.to_string().contains("secrets"));
    assert!(!other.to_string().contains("a07bb86"));

    // A prompt keeps only its length.
    let prompt = serde_json::json!({ "session_id": "s1", "hook_event_name": "UserPromptSubmit", "prompt": "fix the bug" }).to_string();
    let kept = read(
        queue_event(&home, &prompt, &opts("http://x"))
            .unwrap()
            .unwrap(),
    );
    assert_eq!(kept["prompt_length"], 11);
    assert!(!kept.to_string().contains("fix the bug"));

    // Events of no interest are not queued.
    let note =
        serde_json::json!({ "session_id": "s1", "hook_event_name": "Notification" }).to_string();
    assert!(queue_event(&home, &note, &opts("http://x"))
        .unwrap()
        .is_none());
}

#[test]
fn queues_turn_ends_and_session_starts_with_a_config_fingerprint() {
    let home = temp_home("lifecycle");
    let project = temp_home("project");
    std::fs::write(project.join("CLAUDE.md"), "Use mix test.").unwrap();

    let stop = serde_json::json!({ "session_id": "s1", "hook_event_name": "Stop" }).to_string();
    assert!(queue_event(&home, &stop, &opts("http://x"))
        .unwrap()
        .is_some());

    let start = serde_json::json!({
        "session_id": "s1",
        "hook_event_name": "SessionStart",
        "cwd": project
    })
    .to_string();
    let path = queue_event(&home, &start, &opts("http://x"))
        .unwrap()
        .unwrap();
    let entry: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
    let hash = format!("{:016x}", geared::fnv1a(b"Use mix test."));
    assert_eq!(entry["body"]["geared_config"]["CLAUDE.md"], hash);
    assert!(!entry.to_string().contains("Use mix test."));
}

#[test]
fn queues_cursor_shell_commands_and_opencode_usage() {
    let home = temp_home("agents");
    let cursor = serde_json::json!({
        "conversation_id": "c1",
        "hook_event_name": "afterShellExecution",
        "command": "git commit -m x",
        "output": "[main a07bb86] x"
    })
    .to_string();
    assert!(queue_event(&home, &cursor, &opts("http://x"))
        .unwrap()
        .is_some());

    let usage =
        serde_json::json!({ "session_id": "o1", "hook_event_name": "Usage", "message_id": "m1" })
            .to_string();
    assert!(queue_event(&home, &usage, &opts("http://x"))
        .unwrap()
        .is_some());

    let other = serde_json::json!({ "conversation_id": "c1", "hook_event_name": "afterShellExecution", "command": "ls", "output": "secret" }).to_string();
    let kept = read(
        queue_event(&home, &other, &opts("http://x"))
            .unwrap()
            .unwrap(),
    );
    assert_eq!(kept["tool_result_bytes"], 6);
    assert!(!kept.to_string().contains("secret"));
}

#[test]
fn keeps_an_event_through_server_errors_and_sends_it_with_its_headers() {
    let home = temp_home("retry");
    let (url, rx) = server(vec![503, 503, 200]);
    queue_event(&home, &event("git commit -m x"), &opts(&url)).unwrap();

    let result = sync(
        &home,
        &SyncOptions {
            budget: Duration::from_secs(5),
            ..fast()
        },
    )
    .unwrap();

    assert_eq!((result.sent, result.left), (1, 0));
    let (head, body) = rx.recv().unwrap();
    assert!(head.starts_with("POST /v1/hooks"));
    assert!(head.to_lowercase().contains("x-geared-agent: claude_code"));
    assert!(head.to_lowercase().contains("x-geared-team: platform"));
    assert!(head.to_lowercase().contains("authorization: bearer gt_abc"));
    assert!(head.to_lowercase().contains("x-geared-time: "));
    assert!(body.contains("\"tool_use_id\":\"toolu_1\""));
    assert_eq!(rx.iter().count(), 2);
    // The error of the failed tries is gone after the send.
    assert_eq!(geared::status(&home).2, None);
}

#[test]
fn leaves_events_in_the_queue_when_the_server_is_down() {
    let home = temp_home("down");
    // Nothing listens on this port.
    let url = {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        format!("http://{}", l.local_addr().unwrap())
    };
    queue_event(&home, &event("git commit -m x"), &opts(&url)).unwrap();

    let result = sync(&home, &fast()).unwrap();

    assert_eq!((result.sent, result.left), (0, 1));
    assert!(status(&home).2.is_some());
}

#[test]
fn moves_a_rejected_event_out_of_the_way_and_sends_the_next_one() {
    let home = temp_home("reject");
    let (url, _rx) = server(vec![400, 200]);
    queue_event(&home, &event("git commit -m a"), &opts(&url)).unwrap();
    queue_event(&home, &event("git commit -m b"), &opts(&url)).unwrap();

    let result = sync(&home, &fast()).unwrap();

    assert_eq!((result.sent, result.rejected, result.left), (1, 1, 0));
    assert_eq!(status(&home).1, 1);
}

#[test]
fn a_second_sync_waits_for_the_first() {
    let home = temp_home("lock");
    std::fs::write(home.join("sync.lock"), "1").unwrap();
    queue_event(
        &home,
        &event("git commit -m x"),
        &opts("http://127.0.0.1:9"),
    )
    .unwrap();

    let result = sync(&home, &fast()).unwrap();

    assert_eq!((result.sent, result.left), (0, 1));
    // The lock of the other sync stays.
    assert!(home.join("sync.lock").exists());
}
