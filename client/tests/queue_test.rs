use geared::{
    keep, next_wait, outcome, queue_event, queued, request, status, sync, HookOptions, Sent,
    SyncOptions,
};
use serde_json::{json, Value};
use std::fs;
use std::path::PathBuf;
use std::time::{Duration, SystemTime};

fn temp_home(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("geared-test-{name}-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    dir
}

/// A port with nothing on it: bind a listener, read its port, close it.
/// A connection to it is refused, as with a server that is down.
fn closed_port() -> String {
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    format!("http://{}", listener.local_addr().unwrap())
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
    json!({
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

fn entry(path: &PathBuf) -> Value {
    serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap()
}

#[test]
fn keeps_commits_whole_and_other_tool_calls_and_prompts_as_sizes_only() {
    assert_eq!(keep("not json"), None);

    // A commit keeps its output, so the server can read the SHA.
    let commit = keep(&event("git commit -m x")).unwrap();
    assert!(commit.to_string().contains("a07bb86"));

    // Any other command keeps only the tool name and sizes.
    let mut cat: Value = serde_json::from_str(&event("cat secrets.txt")).unwrap();
    cat["tool_name"] = "Bash".into();
    let other = keep(&cat.to_string()).unwrap();
    assert_eq!(other["tool_name"], "Bash");
    assert_eq!(
        other["tool_result_bytes"],
        cat["tool_response"].to_string().len()
    );
    assert!(!other.to_string().contains("secrets"));
    assert!(!other.to_string().contains("a07bb86"));

    // A prompt keeps only its length.
    let prompt = json!({ "session_id": "s1", "hook_event_name": "UserPromptSubmit", "prompt": "fix the bug" });
    let kept = keep(&prompt.to_string()).unwrap();
    assert_eq!(kept["prompt_length"], 11);
    assert!(!kept.to_string().contains("fix the bug"));

    // Cursor sends the command and the output at the top level.
    let cursor = json!({ "conversation_id": "c1", "hook_event_name": "afterShellExecution", "command": "git commit -m x", "output": "[main a07bb86] x" });
    assert!(keep(&cursor.to_string())
        .unwrap()
        .to_string()
        .contains("a07bb86"));
    let ls = json!({ "conversation_id": "c1", "hook_event_name": "afterShellExecution", "command": "ls", "output": "secret" });
    let kept = keep(&ls.to_string()).unwrap();
    assert_eq!(kept["tool_result_bytes"], 6);
    assert!(!kept.to_string().contains("secret"));

    // Turn ends and OpenCode usage stay whole. Other events are not kept.
    for hook in ["Stop", "Usage"] {
        let e = json!({ "session_id": "s1", "hook_event_name": hook, "message_id": "m1" });
        assert_eq!(keep(&e.to_string()), Some(e));
    }
    let note = json!({ "session_id": "s1", "hook_event_name": "Notification" });
    assert_eq!(keep(&note.to_string()), None);
}

#[test]
fn decides_from_the_answer_of_the_server() {
    assert_eq!(outcome(Ok(200)), Sent::Accepted);
    for code in [500, 502, 503, 429] {
        assert_eq!(outcome(Ok(code)), Sent::Retry(format!("HTTP {code}")));
    }
    for code in [400, 401, 404, 422] {
        assert_eq!(outcome(Ok(code)), Sent::Rejected(format!("HTTP {code}")));
    }
    let refused = "Connection refused".to_string();
    assert_eq!(outcome(Err(refused.clone())), Sent::Retry(refused));
}

#[test]
fn doubles_the_wait_after_each_failure_up_to_the_maximum() {
    let max = Duration::from_secs(60);
    let mut wait = Duration::from_secs(1);
    let mut waits = vec![];
    for _ in 0..8 {
        waits.push(wait.as_secs());
        wait = next_wait(wait, max);
    }
    assert_eq!(waits, [1, 2, 4, 8, 16, 32, 60, 60]);
}

#[test]
fn queues_events_in_order_with_the_headers_of_the_request() {
    let home = temp_home("order");
    let a = queue_event(
        &home,
        &event("git commit -m a"),
        &opts("http://geared:4000/"),
    )
    .unwrap()
    .unwrap();
    let b = queue_event(
        &home,
        &event("git commit -m b"),
        &opts("http://geared:4000/"),
    )
    .unwrap()
    .unwrap();
    // A file that a crash left half written has the .tmp name, so sync skips it.
    fs::write(home.join("queue").join("0-1.tmp"), "{\"half").unwrap();

    assert_eq!(queued(&home), [a.clone(), b]);

    let (url, headers, body) = request(&entry(&a));
    assert_eq!(url, "http://geared:4000/v1/hooks");
    let header = |name: &str| {
        headers
            .iter()
            .find(|(k, _)| k == name)
            .map(|(_, v)| v.as_str())
    };
    assert_eq!(header("content-type"), Some("application/json"));
    assert_eq!(header("x-geared-agent"), Some("claude_code"));
    assert_eq!(header("x-geared-team"), Some("platform"));
    assert_eq!(header("authorization"), Some("Bearer gt_abc"));
    assert!(header("x-geared-time").unwrap().parse::<u64>().is_ok());
    assert!(body.contains("\"tool_use_id\":\"toolu_1\""));
}

#[test]
fn queues_session_starts_with_a_config_fingerprint() {
    let home = temp_home("lifecycle");
    let project = temp_home("project");
    fs::write(project.join("CLAUDE.md"), "Use mix test.").unwrap();

    let start = json!({ "session_id": "s1", "hook_event_name": "SessionStart", "cwd": project });
    let path = queue_event(&home, &start.to_string(), &opts("http://x"))
        .unwrap()
        .unwrap();
    let entry = entry(&path);
    let hash = format!("{:016x}", geared::fnv1a(b"Use mix test."));
    assert_eq!(entry["body"]["geared_config"]["CLAUDE.md"], hash);
    assert!(!entry.to_string().contains("Use mix test."));
}

#[test]
fn leaves_events_in_the_queue_when_the_server_is_down() {
    let home = temp_home("down");
    let path = queue_event(&home, &event("git commit -m x"), &opts(&closed_port()))
        .unwrap()
        .unwrap();

    let result = sync(&home, &fast()).unwrap();

    assert_eq!((result.sent, result.rejected, result.left), (0, 0, 1));
    assert!(path.exists());
    assert!(status(&home).2.unwrap().contains("Connection refused"));
}

#[test]
fn moves_a_rejected_event_to_the_failed_folder_and_goes_on_with_the_next() {
    let home = temp_home("reject");
    fs::create_dir_all(home.join("queue")).unwrap();
    // The oldest file is not JSON, so the server can never accept it.
    fs::write(home.join("queue").join("0-1.json"), "not json").unwrap();
    queue_event(&home, &event("git commit -m b"), &opts(&closed_port())).unwrap();

    let result = sync(&home, &fast()).unwrap();

    assert_eq!((result.sent, result.rejected, result.left), (0, 1, 1));
    assert!(home.join("failed").join("0-1.json").exists());
    assert_eq!(status(&home).1, 1);
}

#[test]
fn a_second_sync_waits_for_the_first_unless_its_lock_is_stale() {
    let home = temp_home("lock");
    fs::write(home.join("sync.lock"), "1").unwrap();
    queue_event(&home, &event("git commit -m x"), &opts(&closed_port())).unwrap();

    let result = sync(&home, &fast()).unwrap();

    assert_eq!((result.sent, result.left), (0, 1));
    assert!(home.join("sync.lock").exists());
    assert_eq!(status(&home).2, None);

    // A lock older than 10 minutes belongs to a sync that died.
    let eleven_minutes_ago = SystemTime::now() - Duration::from_secs(660);
    fs::File::options()
        .write(true)
        .open(home.join("sync.lock"))
        .unwrap()
        .set_modified(eleven_minutes_ago)
        .unwrap();

    let result = sync(&home, &fast()).unwrap();

    assert_eq!(result.left, 1);
    assert!(status(&home).2.is_some());
    assert!(!home.join("sync.lock").exists());
}

/// Sends a hook event to a real Geared server. Start one, then run
/// `GEARED_TEST_SERVER=http://localhost:4000 cargo test -- --ignored`.
#[test]
#[ignore]
fn a_real_server_accepts_a_queued_event() {
    let server = std::env::var("GEARED_TEST_SERVER")
        .expect("Set GEARED_TEST_SERVER to the URL of a running Geared server.");
    let home = temp_home("server");
    // An error from an earlier sync goes away after a send.
    fs::write(home.join("last_error"), "1 HTTP 503\n").unwrap();
    let options = HookOptions {
        token: std::env::var("GEARED_TEST_TOKEN").ok(),
        ..opts(&server)
    };
    // A turn end gives one row on the server, with the agent and the team
    // of the headers, in the session `geared-client-test`.
    let stop = json!({ "session_id": "geared-client-test", "hook_event_name": "Stop" });
    queue_event(&home, &stop.to_string(), &options).unwrap();

    let result = sync(&home, &fast()).unwrap();

    assert_eq!((result.sent, result.rejected, result.left), (1, 0, 0));
    assert_eq!(status(&home), (0, 0, None));
}
