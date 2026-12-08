"""Agent file service: turns JSON specs into downloadable PNG/XLSX/PPTX files for the Foundry agent.

Foundry agents published to Teams / M365 Copilot cannot hand out Code Interpreter sandbox files, so the agent
calls this API (OpenAPI tool) and pastes the returned public HTTPS links into its answer.
"""
import datetime as dt
import hmac
import json
import os
import re
import secrets
import shutil
import threading
import time

from flask import Flask, abort, jsonify, request, send_file

import render

API_KEY = os.environ.get("API_KEY", "")
DATA_DIR = os.environ.get("DATA_DIR", "/tmp/agent-files")
RETENTION_DAYS = float(os.environ.get("RETENTION_DAYS", "7"))
PUBLIC_BASE_URL = os.environ.get("PUBLIC_BASE_URL", "").rstrip("/")
MAX_BODY = 8 * 1024 * 1024

MIME = {
    ".png": "image/png",
    ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    ".pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
}

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = MAX_BODY
os.makedirs(DATA_DIR, exist_ok=True)


def _cleanup_loop():
    while True:
        cutoff = time.time() - RETENTION_DAYS * 86400
        for d in os.listdir(DATA_DIR):
            p = os.path.join(DATA_DIR, d)
            try:
                if os.path.getmtime(p) < cutoff:
                    shutil.rmtree(p, ignore_errors=True)
            except OSError:
                pass
        time.sleep(3600)


threading.Thread(target=_cleanup_loop, daemon=True).start()


def _require_key():
    supplied = request.headers.get("x-api-key", "")
    if not API_KEY or not hmac.compare_digest(supplied, API_KEY):
        abort(401)


def _safe_name(name, ext):
    base = re.sub(r"[^A-Za-z0-9._-]+", "-", (name or "").strip()).strip("-.")[:60] or "agent-file"
    if base.lower().endswith(ext):
        base = base[: -len(ext)]
    return base + ext


def _base_url():
    if PUBLIC_BASE_URL:
        return PUBLIC_BASE_URL
    host = request.headers.get("X-Forwarded-Host") or request.host
    return f"https://{host}"


def _store(data, filename, kind, title):
    token = secrets.token_urlsafe(18)
    folder = os.path.join(DATA_DIR, token)
    os.makedirs(folder)
    with open(os.path.join(folder, filename), "wb") as f:
        f.write(data)
    url = f"{_base_url()}/files/{token}/{filename}"
    expires = (dt.datetime.utcnow() + dt.timedelta(days=RETENTION_DAYS)).strftime("%Y-%m-%d %H:%M UTC")
    label = title or filename
    # M365 Copilot strips external markdown images, so the clickable link comes first and is the primary output.
    if kind == "image":
        markdown = (f"**[Open the chart: {label}]({url})**\n\n![{label}]({url})\n\n"
                    f"[Download {filename}]({url}?download=1)")
    else:
        markdown = f"**[Download {filename}]({url})**"
    return jsonify({"url": url, "filename": filename, "sizeBytes": len(data), "expiresUtc": expires,
                    "markdown": markdown})


def _spec():
    _require_key()
    spec = request.get_json(silent=True)
    if not isinstance(spec, dict):
        abort(400, description="Body must be a JSON object.")
    return spec


@app.errorhandler(render.SpecError)
def _spec_error(e):
    return jsonify({"error": str(e)}), 400


@app.errorhandler(400)
@app.errorhandler(401)
@app.errorhandler(404)
@app.errorhandler(413)
def _http_error(e):
    return jsonify({"error": getattr(e, "description", str(e))}), e.code


@app.get("/healthz")
def healthz():
    return {"status": "ok"}


@app.get("/openapi.json")
def openapi():
    with open(os.path.join(os.path.dirname(__file__), "openapi.json"), encoding="utf-8") as f:
        spec = json.load(f)
    spec["servers"] = [{"url": _base_url()}]
    return jsonify(spec)


@app.post("/api/chart")
def create_chart():
    spec = _spec()
    return _store(render.chart_png(spec), _safe_name(spec.get("filename") or spec.get("title"), ".png"), "image",
                  spec.get("title"))


@app.post("/api/dashboard")
def create_dashboard():
    spec = _spec()
    return _store(render.dashboard_png(spec), _safe_name(spec.get("filename") or spec.get("title"), ".png"),
                  "image", spec.get("title"))


@app.post("/api/excel")
def create_excel():
    spec = _spec()
    return _store(render.excel_bytes(spec), _safe_name(spec.get("filename"), ".xlsx"), "file", spec.get("filename"))


@app.post("/api/powerpoint")
def create_powerpoint():
    spec = _spec()
    return _store(render.pptx_bytes(spec), _safe_name(spec.get("filename") or spec.get("title"), ".pptx"), "file",
                  spec.get("title"))


@app.get("/files/<token>/<name>")
def get_file(token, name):
    if not re.fullmatch(r"[A-Za-z0-9_-]{16,64}", token) or "/" in name or "\\" in name or name.startswith("."):
        abort(404)
    path = os.path.join(DATA_DIR, token, name)
    if not os.path.isfile(path):
        abort(404, description="File not found or expired.")
    ext = os.path.splitext(name)[1].lower()
    inline = ext == ".png" and request.args.get("download") is None
    resp = send_file(path, mimetype=MIME.get(ext, "application/octet-stream"), as_attachment=not inline,
                     download_name=name, max_age=3600)
    resp.headers["X-Content-Type-Options"] = "nosniff"
    return resp


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.environ.get("PORT", "8000")))
