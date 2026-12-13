// Official ACP Rust SDK (agent-client-protocol, Apache-2.0) sidecar host for Motolii.
// Bridges NDJSON commands on stdin/stdout to a spawned ACP agent subprocess using Zed's
// official schema and connection layer so protocol updates follow Cargo.toml automatically.
use std::collections::HashMap;
use std::process::Stdio;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use agent_client_protocol::schema::ProtocolVersion;
use agent_client_protocol::v1::ConnectionTo;
use agent_client_protocol::v1::schema::{
    AuthCapabilities, AuthenticateRequest, CancelNotification, ClientCapabilities,
    FileSystemCapabilities, Implementation, InitializeRequest, ListSessionsRequest,
    LoadSessionRequest, LogoutRequest, NewSessionRequest, PromptRequest, ReadTextFileRequest,
    ReadTextFileResponse, RequestPermissionOutcome, RequestPermissionRequest,
    RequestPermissionResponse, SessionNotification, SetSessionConfigOptionRequest,
    SetSessionModeRequest, WriteTextFileRequest, WriteTextFileResponse,
};
use agent_client_protocol::{
    Agent, ByteStreams, Client, Error as AcpError, JsonRpcRequest, UntypedMessage,
};
use serde::Deserialize;
use serde_json::{Map, Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Stdout};
use tokio::process::{Child, Command};
use tokio::sync::{Mutex as AsyncMutex, mpsc, oneshot};
use tokio_util::compat::{TokioAsyncReadCompatExt, TokioAsyncWriteCompatExt};

const MAX_STDERR_TAIL_BYTES: usize = 16 * 1024;
const MAX_STDERR_LINE_BYTES: usize = 64 * 1024;

#[derive(Debug, Deserialize)]
#[serde(tag = "cmd", rename_all = "snake_case")]
enum HostCmd {
    Start {
        id: u64,
        command: String,
        #[serde(default)]
        args: Vec<String>,
        #[serde(default)]
        env: HashMap<String, String>,
        #[serde(default)]
        cwd: String,
        #[serde(default = "default_client_name")]
        client_name: String,
        #[serde(default = "default_client_version")]
        client_version: String,
        #[serde(default)]
        terminal_auth: bool,
    },
    Request {
        id: u64,
        method: String,
        #[serde(default)]
        params: Value,
    },
    Notify {
        id: u64,
        method: String,
        #[serde(default)]
        params: Value,
    },
    Respond {
        id: u64,
        request_id: u64,
        ok: bool,
        #[serde(default)]
        result: Value,
        #[serde(default)]
        error: Option<WireError>,
    },
    Shutdown {
        id: u64,
    },
}

#[derive(Debug, Deserialize)]
struct WireError {
    code: i32,
    message: String,
}

enum InboundReply {
    Ok(Value),
    Err { code: i32, message: String },
}

fn default_client_name() -> String {
    "Motolii".to_string()
}

fn default_client_version() -> String {
    "0".to_string()
}

#[derive(Clone)]
struct OutWriter {
    stdout: Arc<AsyncMutex<Stdout>>,
}

impl OutWriter {
    fn new() -> Self {
        Self {
            stdout: Arc::new(AsyncMutex::new(tokio::io::stdout())),
        }
    }

    async fn emit(&self, payload: Value) -> bool {
        let Ok(mut line) = serde_json::to_string(&payload) else {
            return true;
        };
        line.push('\n');
        let mut out = self.stdout.lock().await;
        if out.write_all(line.as_bytes()).await.is_err() {
            return false;
        }
        out.flush().await.is_ok()
    }

    async fn respond_ok(&self, id: u64, result: Value) {
        let _ = self
            .emit(json!({
                "type": "response",
                "id": id,
                "ok": true,
                "result": result,
            }))
            .await;
    }

    async fn respond_err(&self, id: u64, err: &AcpError, stderr_tail: &str) {
        let code: i32 = err.code.into();
        let _ = self
            .emit(json!({
                "type": "response",
                "id": id,
                "ok": false,
                "error": {
                    "code": code,
                    "message": err.message,
                    "data": err.data,
                },
                "stderr_tail": stderr_tail,
            }))
            .await;
    }

    async fn respond_plain_err(
        &self,
        id: u64,
        code: i32,
        message: impl Into<String>,
        stderr_tail: &str,
    ) {
        let _ = self
            .emit(json!({
                "type": "response",
                "id": id,
                "ok": false,
                "error": {
                    "code": code,
                    "message": message.into(),
                },
                "stderr_tail": stderr_tail,
            }))
            .await;
    }
}

#[derive(Clone, Default)]
struct PendingInbound {
    next_id: Arc<AtomicU64>,
    waiters: Arc<Mutex<HashMap<u64, oneshot::Sender<InboundReply>>>>,
}

struct PendingGuard {
    pending: PendingInbound,
    id: u64,
}

impl Drop for PendingGuard {
    fn drop(&mut self) {
        if let Ok(mut map) = self.pending.waiters.lock() {
            map.remove(&self.id);
        }
    }
}

impl PendingInbound {
    fn register(&self) -> (u64, oneshot::Receiver<InboundReply>, PendingGuard) {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed) + 1;
        let (tx, rx) = oneshot::channel();
        if let Ok(mut map) = self.waiters.lock() {
            map.insert(id, tx);
        }
        let guard = PendingGuard {
            pending: self.clone(),
            id,
        };
        (id, rx, guard)
    }

    fn complete(&self, request_id: u64, reply: InboundReply) {
        if let Ok(mut map) = self.waiters.lock()
            && let Some(tx) = map.remove(&request_id)
        {
            let _ = tx.send(reply);
        }
    }
}

fn append_stderr_tail(buf: &Arc<Mutex<String>>, line: &str) {
    if let Ok(mut guard) = buf.lock() {
        if !guard.is_empty() {
            guard.push('\n');
        }
        guard.push_str(line);
        if guard.len() > MAX_STDERR_TAIL_BYTES {
            let cut = guard.len() - MAX_STDERR_TAIL_BYTES;
            let mut safe = cut;
            while safe < guard.len() && !guard.is_char_boundary(safe) {
                safe += 1;
            }
            guard.drain(..safe);
        }
    }
}

fn read_stderr_tail(buf: &Arc<Mutex<String>>) -> String {
    buf.lock().map(|g| g.clone()).unwrap_or_default()
}

/// Terminates the spawned ACP agent and its process group so `npx`/`uvx` grandchildren never orphan.
async fn kill_child_tree(child: &Arc<AsyncMutex<Child>>) {
    let mut guard = child.lock().await;
    #[cfg(unix)]
    if let Some(pid) = guard.id() {
        // Spawned with `process_group(0)`, so PGID == child PID.
        unsafe {
            libc::killpg(pid as libc::pid_t, libc::SIGKILL);
        }
    }
    let _ = guard.kill().await;
    let _ = guard.wait().await;
}

async fn wait_termination_signal() {
    #[cfg(unix)]
    {
        use tokio::signal::unix::{SignalKind, signal};
        let mut sigterm = signal(SignalKind::terminate()).ok();
        let mut sigint = signal(SignalKind::interrupt()).ok();
        tokio::select! {
            _ = async {
                if let Some(ref mut s) = sigterm {
                    s.recv().await;
                } else {
                    std::future::pending::<()>().await;
                }
            } => {}
            _ = async {
                if let Some(ref mut s) = sigint {
                    s.recv().await;
                } else {
                    std::future::pending::<()>().await;
                }
            } => {}
        }
    }
    #[cfg(not(unix))]
    {
        let _ = tokio::signal::ctrl_c().await;
    }
}

async fn send_typed<Req>(cx: &ConnectionTo<Agent>, params: Value) -> Result<Value, AcpError>
where
    Req: JsonRpcRequest + serde::de::DeserializeOwned,
    Req::Response: serde::Serialize,
{
    let req: Req = serde_json::from_value(params)
        .map_err(|e| AcpError::invalid_params().data(e.to_string()))?;
    let resp = cx.send_request(req).block_task().await?;
    serde_json::to_value(resp).map_err(|e| AcpError::internal_error().data(e.to_string()))
}

async fn dispatch_request(
    cx: ConnectionTo<Agent>,
    method: &str,
    params: Value,
) -> Result<Value, AcpError> {
    match method {
        "session/new" => send_typed::<NewSessionRequest>(&cx, params).await,
        "session/load" => send_typed::<LoadSessionRequest>(&cx, params).await,
        "session/list" => send_typed::<ListSessionsRequest>(&cx, params).await,
        "session/prompt" => send_typed::<PromptRequest>(&cx, params).await,
        "authenticate" => send_typed::<AuthenticateRequest>(&cx, params).await,
        "auth/logout" => send_typed::<LogoutRequest>(&cx, params).await,
        "session/set_config_option" => {
            send_typed::<SetSessionConfigOptionRequest>(&cx, params).await
        }
        "session/set_mode" => send_typed::<SetSessionModeRequest>(&cx, params).await,
        _ => {
            let msg = UntypedMessage::new(method, params)?;
            cx.send_request(msg).block_task().await
        }
    }
}

fn dispatch_notification(
    cx: &ConnectionTo<Agent>,
    method: &str,
    params: Value,
) -> Result<(), AcpError> {
    match method {
        "session/cancel" => {
            let notif: CancelNotification = serde_json::from_value(params)
                .map_err(|e| AcpError::invalid_params().data(e.to_string()))?;
            cx.send_notification(notif)
        }
        _ => {
            let msg = UntypedMessage::new(method, params)?;
            cx.send_notification(msg)
        }
    }
}

fn build_initialize_request(
    client_name: String,
    client_version: String,
    terminal_auth: bool,
) -> InitializeRequest {
    let mut caps_meta = Map::new();
    caps_meta.insert("terminal-auth".to_string(), Value::Bool(terminal_auth));
    let caps = ClientCapabilities::new()
        .fs(FileSystemCapabilities::new()
            .read_text_file(true)
            .write_text_file(true))
        .auth(AuthCapabilities::new().terminal(terminal_auth))
        .meta(caps_meta);
    InitializeRequest::new(ProtocolVersion::V1)
        .client_info(Implementation::new(client_name, client_version))
        .client_capabilities(caps)
}

fn is_blocked_loader_env(key: &str) -> bool {
    let upper = key.to_ascii_uppercase();
    upper == "LD_PRELOAD"
        || upper == "LD_LIBRARY_PATH"
        || upper.starts_with("DYLD_")
        || upper == "NODE_OPTIONS"
}

#[tokio::main]
async fn main() {
    let out = OutWriter::new();
    let (cmd_tx, mut cmd_rx) = mpsc::unbounded_channel::<HostCmd>();

    let out_stdin = out.clone();
    tokio::spawn(async move {
        let mut reader = BufReader::new(tokio::io::stdin());
        let mut raw = Vec::new();
        loop {
            raw.clear();
            match reader.read_until(b'\n', &mut raw).await {
                Ok(0) => break,
                Ok(_) => {
                    let line = String::from_utf8_lossy(&raw);
                    let trimmed = line.trim();
                    if trimmed.is_empty() {
                        continue;
                    }
                    match serde_json::from_str::<HostCmd>(trimmed) {
                        Ok(cmd) => {
                            if cmd_tx.send(cmd).is_err() {
                                break;
                            }
                        }
                        Err(e) => {
                            let id = serde_json::from_str::<Value>(trimmed)
                                .ok()
                                .and_then(|v| v.get("id").and_then(Value::as_u64));
                            if let Some(req_id) = id {
                                out_stdin
                                    .respond_plain_err(
                                        req_id,
                                        -32600,
                                        format!("Invalid host command JSON: {e}"),
                                        "",
                                    )
                                    .await;
                            }
                        }
                    }
                }
                Err(_) => break,
            }
        }
    });

    // First command must be `start` (or `shutdown`).
    let start_cmd = loop {
        tokio::select! {
            _ = wait_termination_signal() => return,
            maybe = cmd_rx.recv() => match maybe {
                Some(HostCmd::Shutdown { id }) => {
                    out.respond_ok(id, Value::Null).await;
                    return;
                }
                Some(cmd @ HostCmd::Start { .. }) => break cmd,
                Some(other) => {
                    let id = match other {
                        HostCmd::Request { id, .. }
                        | HostCmd::Notify { id, .. }
                        | HostCmd::Respond { id, .. }
                        | HostCmd::Start { id, .. }
                        | HostCmd::Shutdown { id } => id,
                    };
                    out.respond_plain_err(id, -32002, "Host not started yet", "").await;
                }
                None => return,
            }
        }
    };

    let HostCmd::Start {
        id: start_id,
        command,
        args,
        env,
        cwd,
        client_name,
        client_version,
        terminal_auth,
    } = start_cmd
    else {
        return;
    };

    let mut proc = Command::new(&command);
    proc.args(&args)
        .env_remove("LD_LIBRARY_PATH")
        .env_remove("LD_PRELOAD")
        .env_remove("DYLD_INSERT_LIBRARIES")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    for (k, v) in &env {
        if !is_blocked_loader_env(k) {
            proc.env(k, v);
        }
    }
    #[cfg(unix)]
    proc.process_group(0);
    if !cwd.trim().is_empty() {
        proc.current_dir(&cwd);
    }

    let mut child = match proc.spawn() {
        Ok(c) => c,
        Err(e) => {
            out.respond_plain_err(
                start_id,
                -32000,
                format!("Failed to spawn {command}: {e}"),
                "",
            )
            .await;
            return;
        }
    };

    let Some(child_stdin) = child.stdin.take() else {
        out.respond_plain_err(start_id, -32000, "Child stdin unavailable", "")
            .await;
        return;
    };
    let Some(child_stdout) = child.stdout.take() else {
        out.respond_plain_err(start_id, -32000, "Child stdout unavailable", "")
            .await;
        return;
    };
    let stderr_tail = Arc::new(Mutex::new(String::new()));
    if let Some(child_stderr) = child.stderr.take() {
        let tail_ref = stderr_tail.clone();
        let out_err = out.clone();
        tokio::spawn(async move {
            let mut reader = BufReader::new(child_stderr);
            let mut buf = Vec::new();
            loop {
                buf.clear();
                match reader.read_until(b'\n', &mut buf).await {
                    Ok(0) => break,
                    Ok(_) => {
                        if buf.len() > MAX_STDERR_LINE_BYTES {
                            buf.truncate(MAX_STDERR_LINE_BYTES);
                        }
                        let text = String::from_utf8_lossy(&buf);
                        let trimmed = text.trim_end_matches(['\r', '\n']);
                        if !trimmed.is_empty() {
                            append_stderr_tail(&tail_ref, trimmed);
                            if !out_err
                                .emit(json!({ "type": "stderr", "line": trimmed }))
                                .await
                            {
                                break;
                            }
                        }
                    }
                    Err(_) => break,
                }
            }
        });
    }

    let child = Arc::new(AsyncMutex::new(child));
    let child_shutdown = child.clone();
    let pending = PendingInbound::default();
    let transport = ByteStreams::new(child_stdin.compat_write(), child_stdout.compat());

    let out_session = out.clone();
    let out_untyped = out.clone();
    let out_perm = out.clone();
    let pending_perm = pending.clone();
    let out_read = out.clone();
    let pending_read = pending.clone();
    let out_write = out.clone();
    let pending_write = pending.clone();
    let out_main = out.clone();
    let tail_main = stderr_tail.clone();

    let run_res = Client
        .v1()
        .name("motolii-acp-host")
        .on_receive_notification(
            async move |notif: SessionNotification, _cx| {
                let params = serde_json::to_value(&notif).unwrap_or(Value::Null);
                let _ = out_session
                    .emit(json!({
                        "type": "notification",
                        "method": "session/update",
                        "params": params,
                    }))
                    .await;
                Ok(())
            },
            agent_client_protocol::on_receive_notification!(),
        )
        .on_receive_notification(
            async move |msg: UntypedMessage, _cx| {
                let _ = out_untyped
                    .emit(json!({
                        "type": "notification",
                        "method": msg.method,
                        "params": msg.params,
                    }))
                    .await;
                Ok(())
            },
            agent_client_protocol::on_receive_notification!(),
        )
        .on_receive_request(
            async move |req: RequestPermissionRequest, responder, cx| {
                let (req_id, rx, guard) = pending_perm.register();
                let params = serde_json::to_value(&req).unwrap_or(Value::Null);
                let _ = out_perm
                    .emit(json!({
                        "type": "inbound_request",
                        "request_id": req_id,
                        "method": "session/request_permission",
                        "params": params,
                    }))
                    .await;
                cx.spawn(async move {
                    let _guard = guard;
                    let _ = match rx.await {
                        Ok(InboundReply::Ok(val)) => {
                            match serde_json::from_value::<RequestPermissionResponse>(val) {
                                Ok(typed) => responder.respond(typed),
                                Err(e) => responder.respond_with_internal_error(e.to_string()),
                            }
                        }
                        Ok(InboundReply::Err { code, message }) => {
                            responder.respond_with_error(AcpError::new(code, message))
                        }
                        Err(_) => responder
                            .respond(RequestPermissionResponse::new(RequestPermissionOutcome::Cancelled)),
                    };
                    Ok(())
                })?;
                Ok(())
            },
            agent_client_protocol::on_receive_request!(),
        )
        .on_receive_request(
            async move |req: ReadTextFileRequest, responder, cx| {
                let (req_id, rx, guard) = pending_read.register();
                let params = serde_json::to_value(&req).unwrap_or(Value::Null);
                let _ = out_read
                    .emit(json!({
                        "type": "inbound_request",
                        "request_id": req_id,
                        "method": "fs/read_text_file",
                        "params": params,
                    }))
                    .await;
                cx.spawn(async move {
                    let _guard = guard;
                    let _ = match rx.await {
                        Ok(InboundReply::Ok(val)) => {
                            let content = val
                                .get("content")
                                .and_then(Value::as_str)
                                .unwrap_or_default()
                                .to_string();
                            responder.respond(ReadTextFileResponse::new(content))
                        }
                        Ok(InboundReply::Err { code, message }) => {
                            responder.respond_with_error(AcpError::new(code, message))
                        }
                        Err(_) => responder.respond_with_internal_error("Read cancelled"),
                    };
                    Ok(())
                })?;
                Ok(())
            },
            agent_client_protocol::on_receive_request!(),
        )
        .on_receive_request(
            async move |req: WriteTextFileRequest, responder, cx| {
                let (req_id, rx, guard) = pending_write.register();
                let params = serde_json::to_value(&req).unwrap_or(Value::Null);
                let _ = out_write
                    .emit(json!({
                        "type": "inbound_request",
                        "request_id": req_id,
                        "method": "fs/write_text_file",
                        "params": params,
                    }))
                    .await;
                cx.spawn(async move {
                    let _guard = guard;
                    let _ = match rx.await {
                        Ok(InboundReply::Ok(_)) => {
                            responder.respond(WriteTextFileResponse::new())
                        }
                        Ok(InboundReply::Err { code, message }) => {
                            responder.respond_with_error(AcpError::new(code, message))
                        }
                        Err(_) => responder.respond_with_internal_error("Write cancelled"),
                    };
                    Ok(())
                })?;
                Ok(())
            },
            agent_client_protocol::on_receive_request!(),
        )
        .connect_with(transport, async move |cx: ConnectionTo<Agent>| {
            let init_req = build_initialize_request(client_name, client_version, terminal_auth);
            // Send the typed official InitializeRequest while keeping the raw JSON
            // response so pre-standard authMethods fields (e.g. untagged `vars`) survive.
            let init_msg = match UntypedMessage::new("initialize", &init_req) {
                Ok(m) => m,
                Err(e) => {
                    let tail = read_stderr_tail(&tail_main);
                    out_main.respond_err(start_id, &e, &tail).await;
                    kill_child_tree(&child_shutdown).await;
                    return Ok(());
                }
            };

            let init_res = tokio::select! {
                res = cx.send_request(init_msg).block_task() => Some(res),
                _ = wait_termination_signal() => None,
                cmd = cmd_rx.recv() => {
                    if let Some(HostCmd::Shutdown { id }) = cmd {
                        kill_child_tree(&child_shutdown).await;
                        out_main.respond_ok(id, Value::Null).await;
                    } else {
                        kill_child_tree(&child_shutdown).await;
                    }
                    std::process::exit(0);
                }
            };
            let Some(init_res) = init_res else {
                kill_child_tree(&child_shutdown).await;
                std::process::exit(0);
            };
            match init_res {
                Ok(val) => {
                    out_main.respond_ok(start_id, val).await;
                }
                Err(e) => {
                    let tail = read_stderr_tail(&tail_main);
                    out_main.respond_err(start_id, &e, &tail).await;
                    kill_child_tree(&child_shutdown).await;
                    return Ok(());
                }
            }

            loop {
                let maybe = tokio::select! {
                    _ = wait_termination_signal() => {
                        kill_child_tree(&child_shutdown).await;
                        std::process::exit(0);
                    }
                    cmd = cmd_rx.recv() => cmd,
                };
                let Some(cmd) = maybe else {
                    // Parent stdin closed (crash / SIGKILL) -> tear down child group immediately.
                    kill_child_tree(&child_shutdown).await;
                    std::process::exit(0);
                };
                match cmd {
                    HostCmd::Start { id, .. } => {
                        out_main
                            .respond_plain_err(id, -32600, "Host already started", "")
                            .await;
                    }
                    HostCmd::Request { id, method, params } => {
                        let cx_task = cx.clone();
                        let out_task = out_main.clone();
                        let tail_task = tail_main.clone();
                        tokio::spawn(async move {
                            match dispatch_request(cx_task, &method, params).await {
                                Ok(val) => out_task.respond_ok(id, val).await,
                                Err(e) => {
                                    let tail = read_stderr_tail(&tail_task);
                                    out_task.respond_err(id, &e, &tail).await;
                                }
                            }
                        });
                    }
                    HostCmd::Notify { id, method, params } => {
                        match dispatch_notification(&cx, &method, params) {
                            Ok(()) => out_main.respond_ok(id, Value::Null).await,
                            Err(e) => {
                                let tail = read_stderr_tail(&tail_main);
                                out_main.respond_err(id, &e, &tail).await;
                            }
                        }
                    }
                    HostCmd::Respond {
                        id,
                        request_id,
                        ok,
                        result,
                        error,
                    } => {
                        let reply = if ok {
                            InboundReply::Ok(result)
                        } else if let Some(err) = error {
                            InboundReply::Err {
                                code: err.code,
                                message: err.message,
                            }
                        } else {
                            InboundReply::Err {
                                code: -32603,
                                message: "Request rejected".to_string(),
                            }
                        };
                        pending.complete(request_id, reply);
                        out_main.respond_ok(id, Value::Null).await;
                    }
                    HostCmd::Shutdown { id } => {
                        kill_child_tree(&child_shutdown).await;
                        out_main.respond_ok(id, Value::Null).await;
                        std::process::exit(0);
                    }
                }
            }
        })
        .await;

    kill_child_tree(&child).await;
    if let Err(e) = run_res {
        let tail = read_stderr_tail(&stderr_tail);
        let _ = out
            .emit(json!({
                "type": "exited",
                "error": e.message,
                "stderr_tail": tail,
            }))
            .await;
    } else {
        let _ = out.emit(json!({ "type": "exited" })).await;
    }
    std::process::exit(0);
}
