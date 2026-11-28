#!/usr/bin/env python3
"""Cloudflare Tunnel 配置控制台后端（仅监听回环地址）。

职责：
  GET  /api/status   返回服务状态、token 指纹（不返回 token 本身）、metrics 摘要
  POST /api/token    保存 tunnel token（0600），并触发 cloudflared 重启
  DELETE /api/token  删除 token，并触发 cloudflared 重启（无 token 时服务不再启动）
  GET  /api/version  返回 cloudflared 版本

设计约束：
  * 只用 Python 标准库（TOS 自带 3.10），无第三方依赖，便于审计；
  * 绑定 127.0.0.1，由 TOS nginx 反代；不监听对外端口；
  * 不 sudo、不 polkit：写 token 后 touch restart-request，
    由 systemd 的 .path 单元（root）重启主服务；
  * token 只写盘，绝不回显、绝不写日志。
"""
import argparse
import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_BODY = 16 * 1024
TOKEN_RE = re.compile(r"^[A-Za-z0-9+/=_.\-]{16,8192}$")
CSRF_HEADER = "X-Requested-With"
CSRF_VALUE = "cloudflared-ui"

ARGS = None


def log(msg: str) -> None:
    sys.stderr.write("[cloudflared-ui] " + msg + "\n")
    sys.stderr.flush()


def token_path() -> str:
    return os.path.join(ARGS.state_dir, "token")


def read_token_fp() -> str:
    try:
        with open(token_path(), "rb") as f:
            data = f.read()
        if not data.strip():
            return ""
        return hashlib.sha256(data.strip()).hexdigest()[:12]
    except OSError:
        return ""


def write_token(token: str) -> None:
    os.makedirs(ARGS.state_dir, mode=0o700, exist_ok=True)
    tmp = token_path() + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, token.encode("utf-8"))
        os.write(fd, b"\n")
    finally:
        os.close(fd)
    os.replace(tmp, token_path())


def remove_token() -> bool:
    try:
        os.unlink(token_path())
        return True
    except FileNotFoundError:
        return False


def trigger_restart() -> None:
    try:
        with open(os.path.join(ARGS.state_dir, "restart-request"), "w") as f:
            f.write("1\n")
    except OSError as exc:  # noqa: BLE001
        log("trigger restart failed: %s" % exc)


def service_state() -> str:
    try:
        out = subprocess.run(
            ["/usr/bin/systemctl", "is-active", "cloudflared"],
            capture_output=True, text=True, timeout=3,
        )
        state = (out.stdout or "").strip()
        return state or "unknown"
    except Exception:  # noqa: BLE001
        return "unknown"


def metrics_summary() -> dict:
    """从 cloudflared 的 Prometheus metrics 里取几个关键指标。"""
    wanted = {
        "cloudflared_tunnel_ha_connections": "connections",
        "cloudflared_tunnel_total_requests": "requests",
        "cloudflared_tunnel_request_errors": "errors",
        "cloudflared_tunnel_active_streams": "streams",
    }
    result = {}
    try:
        conn = http.client.HTTPConnection("127.0.0.1", 20241, timeout=2)
        conn.request("GET", "/metrics")
        body = conn.getresponse().read().decode("utf-8", "replace")
        conn.close()
        for line in body.splitlines():
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            if len(parts) < 2:
                continue
            name = parts[0].split("{", 1)[0]
            if name in wanted:
                result[wanted[name]] = parts[1]
    except Exception:  # noqa: BLE001
        pass
    return result


def cloudflared_version() -> str:
    try:
        out = subprocess.run(
            [os.path.join(ARGS.app_dir, "bin", "cloudflared"), "--version"],
            capture_output=True, text=True, timeout=3,
        )
        text = (out.stdout or out.stderr or "").strip().splitlines()
        return text[0] if text else ""
    except Exception:  # noqa: BLE001
        return ""


class Handler(BaseHTTPRequestHandler):
    server_version = "cloudflared-ui/1.0"

    def log_message(self, fmt, *args):  # 不记录请求体；只记路径
        sys.stderr.write("[cloudflared-ui] %s\n" % (fmt % args))

    def _send(self, code: int, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(body)

    def _csrf_ok(self) -> bool:
        return self.headers.get(CSRF_HEADER, "") == CSRF_VALUE

    def _read_json(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length <= 0 or length > MAX_BODY:
            return None
        raw = self.rfile.read(length)
        try:
            return json.loads(raw.decode("utf-8"))
        except Exception:  # noqa: BLE001
            return None

    def do_GET(self):  # noqa: N802
        if self.path == "/api/status":
            self._send(200, {
                "token_set": os.path.exists(token_path()),
                "token_fp": read_token_fp(),
                "service": service_state(),
                "metrics": metrics_summary(),
                "version": cloudflared_version(),
            })
            return
        if self.path == "/api/version":
            self._send(200, {"version": cloudflared_version()})
            return
        self._send(404, {"error": "not found"})

    def do_POST(self):  # noqa: N802
        if self.path != "/api/token":
            self._send(404, {"error": "not found"})
            return
        if not self._csrf_ok():
            self._send(403, {"error": "missing csrf header"})
            return
        data = self._read_json()
        if not isinstance(data, dict):
            self._send(400, {"error": "invalid json"})
            return
        token = data.get("token")
        if not isinstance(token, str) or not TOKEN_RE.match(token.strip()):
            self._send(400, {"error": "invalid token format"})
            return
        try:
            write_token(token.strip())
            trigger_restart()
        except Exception as exc:  # noqa: BLE001
            log("save token failed: %s" % exc)
            self._send(500, {"error": "cannot save token"})
            return
        log("token saved (fingerprint %s)" % read_token_fp())
        self._send(200, {"ok": True, "token_fp": read_token_fp()})

    def do_DELETE(self):  # noqa: N802
        if self.path != "/api/token":
            self._send(404, {"error": "not found"})
            return
        if not self._csrf_ok():
            self._send(403, {"error": "missing csrf header"})
            return
        removed = remove_token()
        trigger_restart()
        log("token removed=%s" % removed)
        self._send(200, {"ok": True, "removed": removed})


def main() -> None:
    global ARGS
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=8099)
    parser.add_argument("--state-dir", default="/var/lib/cloudflared")
    parser.add_argument("--webui", default="/usr/local/cloudflared/webui")
    parser.add_argument("--app-dir", default="/usr/local/cloudflared")
    ARGS = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Handler)
    log("listening on 127.0.0.1:%d (state=%s)" % (ARGS.port, ARGS.state_dir))
    server.serve_forever()


if __name__ == "__main__":
    main()
