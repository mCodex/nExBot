use std::{
    fs,
    net::TcpStream,
    path::{Path, PathBuf},
    process::{Child, Command},
    thread,
    time::{Duration, Instant},
};

use serde_json::{Value, json};
use tungstenite::{Message, WebSocket, client, client::IntoClientRequest, connect};

fn spawn(suffix: &str, goal: Option<[&str; 3]>) -> (Child, PathBuf, String, String, String) {
    let path = std::env::temp_dir().join(format!(
        "nexbot-probe-{}-{suffix}.session",
        std::process::id()
    ));
    let mut command = Command::new(env!("CARGO_BIN_EXE_nexbot-engine"));
    command
        .arg(if goal.is_some() {
            "preview"
        } else {
            "diagnose"
        })
        .arg(&path);
    if let Some(goal) = goal {
        command.args(goal);
    }
    let mut engine = command
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .unwrap();

    let deadline = Instant::now() + Duration::from_secs(5);
    let rendezvous = loop {
        if let Ok(contents) = fs::read_to_string(&path)
            && contents.ends_with('\n')
            && contents.lines().count() == 3
        {
            break contents;
        }
        if Instant::now() >= deadline {
            let _ = engine.kill();
            let _ = engine.wait();
            panic!("engine did not publish rendezvous");
        }
        thread::sleep(Duration::from_millis(10));
    };

    assert_eq!(rendezvous.lines().count(), 3);
    let mut lines = rendezvous.lines();
    let port = lines.next().unwrap();
    let token = lines.next().unwrap();
    let proof = lines.next().unwrap();
    (
        engine,
        path,
        format!("ws://127.0.0.1:{port}/"),
        token.to_owned(),
        proof.to_owned(),
    )
}

#[test]
fn engine_accepts_only_the_rendezvous_and_completes_a_native_probe_reply() {
    let (engine, path, endpoint, token, proof) = spawn("probe", None);
    let mut request = endpoint.as_str().into_client_request().unwrap();
    request
        .headers_mut()
        .insert("origin", endpoint.trim_end_matches('/').parse().unwrap());
    let (mut client, _) = connect(request).unwrap();
    let version = env!("CARGO_PKG_VERSION");

    client.send(Message::text(json!({
        "type": "hello", "protocol": 1, "bridge_version": version, "path_probe": true, "token": token
    }).to_string())).unwrap();
    client.send(Message::Ping(Vec::new().into())).unwrap();
    let ready: Value = serde_json::from_str(client.read().unwrap().to_text().unwrap()).unwrap();
    assert_eq!(ready["type"], "ready");
    assert_eq!(ready["proof"], proof);
    assert_eq!(ready["protocol"], 1);
    assert_eq!(ready["worker_version"], env!("CARGO_PKG_VERSION"));
    assert_eq!(ready["heal_timing"], true);
    assert_eq!(ready["creature_moves"], false);

    assert!(matches!(client.read().unwrap(), Message::Pong(_)));

    client
        .send(Message::text(
            json!({
                "type": "snapshot", "sequence": 1, "position": {"x": 60, "y": 100, "z": 7}
            })
            .to_string(),
        ))
        .unwrap();
    let probe: Value = serde_json::from_str(client.read().unwrap().to_text().unwrap()).unwrap();
    assert_eq!(probe["destination"], json!({"x": 61, "y": 100, "z": 7}));
    client
        .send(Message::text(
            r#"{"type":"ack","sequence":2,"id":1,"path_result":0}"#,
        ))
        .unwrap();
    client
        .send(Message::text(
            r#"{"type":"move","sequence":3,"position":{"x":61,"y":100,"z":7}}"#,
        ))
        .unwrap();
    client.close(None).unwrap();

    let output = engine.wait_with_output().unwrap();
    assert!(output.status.success());
    assert!(
        String::from_utf8(output.stdout)
            .unwrap()
            .lines()
            .any(|line| line == "nexbot-ipc-health-v1")
    );
    assert!(!path.exists());
}

#[test]
fn cancelled_probe_ack_keeps_connection_open() {
    let (engine, _, endpoint, token, _) = spawn("cancelled-probe", None);
    let (mut client, _) = connect(endpoint).unwrap();
    for frame in [
        json!({"type":"hello","protocol":1,"bridge_version":env!("CARGO_PKG_VERSION"),"path_probe":true,"token":token}),
        json!({"type":"snapshot","sequence":1,"position":{"x":60,"y":100,"z":7}}),
        json!({"type":"move","sequence":2,"position":{"x":61,"y":100,"z":7}}),
        json!({"type":"ack","sequence":3,"id":1,"path_result":0}),
        json!({"type":"move","sequence":4,"position":{"x":62,"y":100,"z":7}}),
    ] {
        let expect_reply = matches!(frame["type"].as_str(), Some("hello" | "snapshot"));
        client.send(Message::text(frame.to_string())).unwrap();
        if expect_reply {
            assert!(client.read().unwrap().is_text());
        }
    }
    client.send(Message::Ping(Vec::new().into())).unwrap();
    assert!(matches!(client.read().unwrap(), Message::Pong(_)));
    client.close(None).unwrap();
    let output = engine.wait_with_output().unwrap();
    assert!(output.status.success());
    assert!(
        !String::from_utf8(output.stdout)
            .unwrap()
            .contains("nexbot-ipc-health-v1")
    );
}

#[test]
fn rejects_browser_origins_and_consumes_invalid_handshakes() {
    let (engine, path, endpoint, _, _) = spawn("origin", None);
    let mut request = endpoint.into_client_request().unwrap();
    request
        .headers_mut()
        .insert("origin", "https://example.com".parse().unwrap());
    assert!(connect(request).is_err());
    assert!(!engine.wait_with_output().unwrap().status.success());
    assert!(!path.exists());
}

#[test]
fn rejects_invalid_text_without_echoing_the_payload() {
    let (engine, path, endpoint, _, _) = spawn("bad-frame", None);
    let (mut client, _) = connect(endpoint).unwrap();
    client
        .send(Message::text("sentinel-secret-that-must-not-be-echoed"))
        .unwrap();
    let outcome = engine.wait_with_output().unwrap();
    assert!(!outcome.status.success());
    assert!(
        !String::from_utf8(outcome.stderr)
            .unwrap()
            .contains("sentinel-secret")
    );
    assert!(!path.exists());
}

#[test]
fn version_and_usage_have_distinct_exit_status() {
    let mut cli = Command::new(env!("CARGO_BIN_EXE_nexbot-engine"));
    let version = cli.arg("--version").output().unwrap();
    assert!(version.status.success());
    assert!(
        String::from_utf8(version.stdout)
            .unwrap()
            .contains(env!("CARGO_PKG_VERSION"))
    );

    let usage = Command::new(env!("CARGO_BIN_EXE_nexbot-engine"))
        .arg("--unknown")
        .output()
        .unwrap();
    assert!(!usage.status.success());
    assert!(String::from_utf8(usage.stderr).unwrap().contains("usage"));
}

#[test]
fn preview_process_reuses_the_native_route_and_reports_a_blocked_step() {
    let (engine, path, endpoint, token, _) = spawn("route", Some(["62", "100", "7"]));
    let (mut client, _) = connect(endpoint).unwrap();
    client.send(Message::text(json!({
        "type": "hello", "protocol": 1, "bridge_version": env!("CARGO_PKG_VERSION"), "path_probe": true, "token": token
    }).to_string())).unwrap();
    assert!(client.read().unwrap().is_text());

    client
        .send(Message::text(
            r#"{"type":"snapshot","sequence":1,"position":{"x":60,"y":100,"z":7}}"#,
        ))
        .unwrap();
    let probe: Value = serde_json::from_str(client.read().unwrap().to_text().unwrap()).unwrap();
    assert_eq!(probe["type"], "route_probe");
    assert_eq!(probe["destination"], json!({"x": 62, "y": 100, "z": 7}));
    client
        .send(Message::text(
            r#"{"type":"route_ack","sequence":2,"id":1,"directions":[1,1]}"#,
        ))
        .unwrap();

    let watch: Value = serde_json::from_str(client.read().unwrap().to_text().unwrap()).unwrap();
    assert_eq!(
        watch,
        json!({"type": "watch_tile", "position": {"x":61,"y":100,"z":7}})
    );
    client.send(Message::text(r#"{"type":"tile","sequence":3,"position":{"x":61,"y":100,"z":7},"walkable":false,"ignore_creatures":true}"#)).unwrap();
    client.close(None).unwrap();

    let output = engine.wait_with_output().unwrap();
    assert!(output.status.success());
    let logs = String::from_utf8(output.stdout).unwrap();
    assert!(logs.contains("preview next tile 61,100,7"));
    assert!(logs.contains("preview waiting for creature at 61,100,7"));
    assert!(!logs.contains("nexbot-ipc-health-v1"));
    assert!(!path.exists());
}

struct Service {
    engine: Child,
    dir: PathBuf,
}

impl Drop for Service {
    fn drop(&mut self) {
        let _ = self.engine.kill();
        let _ = self.engine.wait();
        let _ = fs::remove_dir_all(&self.dir);
    }
}

fn connect_service(path: &Path, previous: &mut String) -> WebSocket<TcpStream> {
    let deadline = Instant::now() + Duration::from_secs(5);
    let offer = loop {
        if let Ok(text) = fs::read_to_string(path)
            && text.ends_with('\n')
            && text.lines().count() == 3
            && text != *previous
        {
            break text;
        }
        assert!(
            Instant::now() < deadline,
            "service did not advertise a fresh offer"
        );
        thread::sleep(Duration::from_millis(10));
    };
    let mut lines = offer.lines();
    let port = lines.next().unwrap().parse::<u16>().unwrap();
    let token = lines.next().unwrap();
    let proof = lines.next().unwrap();
    if let Some(previous_token) = previous.lines().nth(1) {
        assert!(token != previous_token, "service reused an offer token");
    }

    let stream = TcpStream::connect_timeout(
        &std::net::SocketAddr::from(([127, 0, 0, 1], port)),
        Duration::from_secs(3),
    )
    .unwrap();
    stream
        .set_read_timeout(Some(Duration::from_secs(3)))
        .unwrap();
    stream
        .set_write_timeout(Some(Duration::from_secs(3)))
        .unwrap();
    let (mut socket, _) = client(format!("ws://127.0.0.1:{port}/"), stream).unwrap();
    let ready = exchange(
        &mut socket,
        json!({
            "type": "hello", "protocol": 1, "bridge_version": env!("CARGO_PKG_VERSION"),
            "path_probe": true, "token": token
        }),
    );
    assert_eq!(ready["type"], "ready");
    assert_eq!(ready["protocol"], 1);
    assert!(
        ready["proof"] == proof,
        "service did not prove possession of the current offer"
    );
    *previous = offer;
    socket
}

fn exchange(socket: &mut WebSocket<TcpStream>, frame: Value) -> Value {
    socket.send(Message::text(frame.to_string())).unwrap();
    serde_json::from_str(socket.read().unwrap().to_text().unwrap()).unwrap()
}

fn snapshot(socket: &mut WebSocket<TcpStream>, x: i32) {
    let probe = exchange(
        socket,
        json!({
            "type": "snapshot", "sequence": 1, "position": {"x": x, "y": 100, "z": 7}
        }),
    );
    assert_eq!(probe["type"], "probe");
    assert_eq!(probe["id"], 1);
    assert_eq!(probe["destination"], json!({"x": x + 1, "y": 100, "z": 7}));
}

fn loot(socket: &mut WebSocket<TcpStream>, sequence: u32, monster: &str, reports: u32) {
    let reply = exchange(
        socket,
        json!({
            "type": "loot_report", "sequence": sequence, "monster": monster, "nonempty": true
        }),
    );
    assert_eq!(reply["type"], "loot_summary");
    assert_eq!(reply["monster"], monster);
    assert_eq!(
        reply["total"],
        json!({"reports": reports, "nonempty": reports})
    );
    assert_eq!(reply["monster_total"], reply["total"]);
}

#[test]
fn service_isolates_sessions_and_reuses_a_slot_after_disconnect() {
    let dir = std::env::temp_dir().join(format!("nexbot service {}", std::process::id()));
    fs::create_dir(&dir).unwrap();
    let path = dir.join("rust-service-session");
    fs::write(&path, "stale").unwrap();
    let engine = Command::new(env!("CARGO_BIN_EXE_nexbot-engine"))
        .arg("serve")
        .arg(&dir)
        .spawn()
        .unwrap();
    let _service = Service { engine, dir };

    let mut previous = String::new();
    let mut clients: Vec<_> = (0..8)
        .map(|_| connect_service(&path, &mut previous))
        .collect();
    assert!(
        !path.exists(),
        "service advertised beyond the eight-session limit"
    );
    assert_eq!(
        fs::read_to_string(path.with_file_name("rust-worker-version")).unwrap(),
        concat!(env!("CARGO_PKG_VERSION"), "\n")
    );
    let duplicate = Command::new(env!("CARGO_BIN_EXE_nexbot-engine"))
        .arg("serve")
        .arg(path.parent().unwrap())
        .output()
        .unwrap();
    assert!(!duplicate.status.success());

    for (index, socket) in clients.iter_mut().enumerate() {
        snapshot(socket, 60 + i32::try_from(index).unwrap());
        loot(socket, 2, &format!("monster-{index}"), 1);
    }
    drop(clients.pop().unwrap());
    let mut reconnected = connect_service(&path, &mut previous);
    snapshot(&mut reconnected, 77);
    loot(&mut reconnected, 2, "monster-7", 1);

    for (index, socket) in clients.iter_mut().enumerate() {
        loot(socket, 3, &format!("monster-{index}"), 2);
    }
}

#[test]
fn tactical_replay_checks_decisions_and_reports_series() {
    let fixture = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/tactical.jsonl");
    let outcome = Command::new(env!("CARGO_BIN_EXE_nexbot-engine"))
        .args(["replay", fixture, "2"])
        .output()
        .unwrap();
    assert!(outcome.status.success(), "{:?}", outcome.stderr);
    let report = String::from_utf8(outcome.stdout).unwrap();
    assert_eq!(report.lines().count(), 30);
    assert!(report.contains("operation=target_rank series=5 samples=2"));
}
