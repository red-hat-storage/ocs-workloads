#!/usr/bin/env python3
import hashlib
import json
import logging
import os
import random
import secrets
import signal
import socket
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone, timedelta

try:
    from faker import Faker
    fake = Faker()
except ImportError:
    class FakeFallback:
        def word(self): return "sample"
        def random_int(self, a=1, b=100): return random.randint(a, b)
    fake = FakeFallback()

# ─────────────────────────────────────────────
# Global setup & Logging
# ─────────────────────────────────────────────
os.environ["PYTHONUNBUFFERED"] = "1"
sys.stdout.reconfigure(line_buffering=True)
sys.stderr.reconfigure(line_buffering=True)

LOG_LEVEL = os.environ.get("LOG_LEVEL", "INFO").upper()
logging.basicConfig(
    format="%(asctime)s - [%(levelname)s] - [%(threadName)s] - %(message)s",
    level=getattr(logging, LOG_LEVEL, logging.INFO),
    stream=sys.stdout,
)
logger = logging.getLogger("filebrowser-rdr-writer")

# Unique writer identity per pod
WRITER_ID = os.environ.get("WRITER_ID") or socket.gethostname() or f"writer-{secrets.token_hex(4)}"
CONFIG_PATH = os.getenv("CONFIG_PATH", "/config")
stop_requested = False


# ─────────────────────────────────────────────
# Signal handling
# ─────────────────────────────────────────────
def handle_termination(signum, frame):
    global stop_requested
    sig_name = signal.Signals(signum).name
    logger.info(f"🛑 Received signal {sig_name} ({signum}) — stopping gracefully...")
    stop_requested = True


signal.signal(signal.SIGTERM, handle_termination)
signal.signal(signal.SIGINT, handle_termination)


# ─────────────────────────────────────────────
# Utility functions
# ─────────────────────────────────────────────
def run_cmd(cmd, timeout=120):
    """Execute shell command and capture stdout, stderr, and return code."""
    try:
        result = subprocess.run(
            cmd,
            shell=True,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        return result.stdout.strip(), result.stderr.strip(), result.returncode
    except subprocess.TimeoutExpired:
        logger.warning(f"Command timed out after {timeout}s: {cmd[:100]}...")
        return "", "Timeout", 124
    except Exception as e:
        logger.warning(f"Command execution error: {e}")
        return "", str(e), 1


# ─────────────────────────────────────────────
# Config loader
# ─────────────────────────────────────────────
def load_config():
    """Load config values from mounted ConfigMap or environment variables."""
    cfg = {
        "FB_USERNAME": os.environ.get("FB_USERNAME", "admin"),
        "FB_PASSWORD": os.environ.get("FB_PASSWORD", "admin123"),
        "UPLOAD_MINUTES": os.environ.get("UPLOAD_MINUTES", "5"),
        "COOLDOWN_MINUTES": os.environ.get("COOLDOWN_MINUTES", "1"),
        "MIN_FILE_MB": os.environ.get("MIN_FILE_MB", "10"),
        "MAX_FILE_MB": os.environ.get("MAX_FILE_MB", "50"),
        "UPLOAD_DELAY_SEC": os.environ.get("UPLOAD_DELAY_SEC", "10"),
        "VERIFY_DOWNLOAD": os.environ.get("VERIFY_DOWNLOAD", "true"),
        "CLEAN_TMP": os.environ.get("CLEAN_TMP", "true"),
        "DEBUG": os.environ.get("DEBUG", "false"),
        "ITERATIONS": os.environ.get("ITERATIONS", "0"),
    }
    for k in cfg.keys():
        f = os.path.join(CONFIG_PATH, k)
        if os.path.exists(f):
            try:
                with open(f) as fh:
                    cfg[k] = fh.read().strip()
            except Exception as e:
                logger.warning(f"Could not read config file {f}: {e}")

    cfg["DEBUG"] = str(cfg["DEBUG"]).lower() in ("true", "1", "yes")
    cfg["CLEAN_TMP"] = str(cfg["CLEAN_TMP"]).lower() in ("true", "1", "yes")
    cfg["VERIFY_DOWNLOAD"] = str(cfg["VERIFY_DOWNLOAD"]).lower() in ("true", "1", "yes")
    cfg["ITERATIONS"] = int(cfg["ITERATIONS"]) if str(cfg["ITERATIONS"]).lstrip("-").isdigit() else 0
    return cfg


# ─────────────────────────────────────────────
# FileBrowser communication helpers
# ─────────────────────────────────────────────
service_host = os.getenv("FILEBROWSER_SERVICE_HOST")
service_port = os.getenv("FILEBROWSER_SERVICE_PORT", "80")
BASE_URL = f"http://{service_host}:{service_port}" if service_host else os.getenv("BASE_URL", "http://localhost:8080")


def get_api_token(config):
    """Authenticate to FileBrowser and return token."""
    username = config["FB_USERNAME"]
    password = config["FB_PASSWORD"]
    cmd = (
        f"curl -s -m 10 -H 'Content-Type: application/json' "
        f"{BASE_URL}/api/login "
        f"--data '{{\"username\":\"{username}\",\"password\":\"{password}\",\"recaptcha\":\"\"}}'"
    )
    out, err, code = run_cmd(cmd)
    if code != 0 or not out:
        logger.warning(f"[AUTH] ⚠️ No valid response from FileBrowser login: {err}")
        return None

    # Plain text JWT token check
    if out.count(".") == 2 and len(out) > 50:
        logger.info("[AUTH] ✅ Authenticated successfully (raw JWT token).")
        return out
    try:
        data = json.loads(out)
        token = data.get("jwt") or data.get("token")
        if token:
            logger.info("[AUTH] ✅ Authenticated successfully (JSON response).")
            return token
    except Exception:
        logger.debug(f"[AUTH] Non-JSON login response: {out[:200]}")
    return None


def check_health():
    """Check FileBrowser health by probing /api/."""
    cmd = f"curl -s -m 5 -o /dev/null -w '%{{http_code}}' {BASE_URL}/api/"
    out, _, code = run_cmd(cmd)
    return out in ("200", "401", "403")


def create_remote_folder(folder_name, token):
    """Creates a directory on FileBrowser if it does not already exist."""
    folder_name = folder_name.strip("/")
    auth = f"--header 'X-Auth:{token}'" if token else ""
    cmd = (
        f"curl -s -m 15 -o /dev/null -w '%{{http_code}}' "
        f"-X POST {auth} "
        f"{BASE_URL}/api/resources/{folder_name}/?override=false "
        f"--data '{{}}'"
    )
    code_out, _, _ = run_cmd(cmd)
    return code_out


def upload_remote_file(local_path, remote_folder, token):
    """Uploads a local file to FileBrowser and returns HTTP status code."""
    remote_folder = remote_folder.strip("/")
    filename = os.path.basename(local_path)
    auth = f"-H 'X-Auth:{token}'" if token else ""
    cmd = (
        f"curl -s -m 180 -o /dev/null -w '%{{http_code}}' "
        f"-X POST {auth} "
        f"-F 'files=@{local_path}' "
        f"'{BASE_URL}/api/resources/{remote_folder}/{filename}?override=true'"
    )
    code_out, err, _ = run_cmd(cmd)
    return code_out


def download_and_verify_checksum(remote_path, expected_sha256, token):
    """
    Downloads remote file stream and verifies computed SHA-256 against expected hash.
    Detects bit-rot, truncation, and replication data corruption.
    """
    remote_path = remote_path.lstrip("/")
    auth = f"-H 'X-Auth:{token}'" if token else ""
    cmd = f"curl -s -f -m 180 {auth} '{BASE_URL}/api/raw/{remote_path}'"

    try:
        proc = subprocess.Popen(cmd, shell=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        hasher = hashlib.sha256()
        total_bytes = 0

        while True:
            chunk = proc.stdout.read(64 * 1024)
            if not chunk:
                break
            hasher.update(chunk)
            total_bytes += len(chunk)

        proc.wait()
        if proc.returncode != 0:
            logger.warning(f"[CORRUPTION-CHECK] ⚠️ Download failed for {remote_path} (returncode={proc.returncode})")
            return False

        calculated_sha256 = hasher.hexdigest()
        if calculated_sha256 == expected_sha256:
            logger.info(
                f"[CORRUPTION-CHECK] ✅ Remote file verified intact ({total_bytes / (1024*1024):.2f} MB): "
                f"{remote_path} (SHA-256 matched: {calculated_sha256[:16]}...)"
            )
            return True
        else:
            logger.error(
                f"[DATA-CORRUPTION] ❌ Checksum mismatch for {remote_path}! "
                f"Expected={expected_sha256} != Downloaded={calculated_sha256}"
            )
            return False
    except Exception as e:
        logger.warning(f"[CORRUPTION-CHECK] Error verifying {remote_path}: {e}")
        return False


def create_payload_file(file_path, size_mb, writer_id, seq_id):
    """
    Generates binary file with structured header and calculates SHA-256 hash.
    """
    now_utc = datetime.now(timezone.utc).isoformat()
    host_name = socket.gethostname()
    hasher = hashlib.sha256()

    header = json.dumps({
        "writer_id": writer_id,
        "seq_id": seq_id,
        "timestamp": now_utc,
        "host": host_name,
        "size_mb": size_mb,
    }).encode("utf-8") + b"\n---HEADER_END---\n"

    target_bytes = size_mb * 1024 * 1024
    bytes_written = 0

    with open(file_path, "wb") as f:
        f.write(header)
        hasher.update(header)
        bytes_written += len(header)

        chunk_size = 64 * 1024
        while bytes_written < target_bytes:
            remaining = target_bytes - bytes_written
            to_write = min(chunk_size, remaining)
            chunk = os.urandom(to_write)
            f.write(chunk)
            hasher.update(chunk)
            bytes_written += len(chunk)

    sha256_hash = hasher.hexdigest()
    return sha256_hash, bytes_written


# ─────────────────────────────────────────────
# Upload Cycle (Work Unit)
# ─────────────────────────────────────────────
def upload_cycle(token, state, config):
    global stop_requested

    upload_minutes = int(config["UPLOAD_MINUTES"])
    cooldown_minutes = int(config["COOLDOWN_MINUTES"])
    min_mb = int(config["MIN_FILE_MB"])
    max_mb = int(config["MAX_FILE_MB"])
    delay_sec = int(config["UPLOAD_DELAY_SEC"])
    verify_download = config["VERIFY_DOWNLOAD"]

    folder_prefix = f"rdr_dataset_{WRITER_ID}_{datetime.now(timezone.utc).strftime('%Y%m%d_%H%M%S')}"
    create_remote_folder(folder_prefix, token)

    end_time = datetime.now(timezone.utc) + timedelta(minutes=upload_minutes)
    logger.info(f"🚀 Writer '{WRITER_ID}' starting upload cycle in remote folder '{folder_prefix}' for {upload_minutes} min(s)...")

    while datetime.now(timezone.utc) < end_time and not stop_requested:
        config.update(load_config())
        state["seq_id"] += 1
        current_seq = state["seq_id"]

        size_mb = random.randint(min_mb, max_mb)
        tmp_filename = f"payload_{WRITER_ID}_seq{current_seq:06d}_{fake.word()}.bin"
        tmp_filepath = os.path.join(tempfile.gettempdir(), tmp_filename)

        # Generate file and calculate SHA-256
        sha256_hash, bytes_written = create_payload_file(tmp_filepath, size_mb, WRITER_ID, current_seq)

        start_upload_t = time.perf_counter()
        code = upload_remote_file(tmp_filepath, folder_prefix, token)
        upload_duration = time.perf_counter() - start_upload_t

        if code in ("401", "403"):
            logger.info("🔐 Token expired during upload — re-authenticating...")
            token = get_api_token(config)
            code = upload_remote_file(tmp_filepath, folder_prefix, token)

        if code in ("200", "201"):
            upload_success_time = datetime.now(timezone.utc)

            # RTO recovery detection
            if state["outage_start"] is not None:
                recovery_time = upload_success_time
                rto_sec = (recovery_time - state["outage_start"]).total_seconds()
                rpo_sec = (
                    (recovery_time - state["last_successful_upload_time"]).total_seconds()
                    if state["last_successful_upload_time"]
                    else 0.0
                )
                logger.info(
                    f"[RTO] ✅ FileBrowser RECOVERED at {recovery_time.isoformat()} | "
                    f"RTO={rto_sec:.2f}s | Elapsed RPO-Window={rpo_sec:.2f}s"
                )
                state["outage_start"] = None

            state["last_successful_upload_time"] = upload_success_time
            state["uploaded_records"].append({
                "writer_id": WRITER_ID,
                "seq_id": current_seq,
                "remote_path": f"{folder_prefix}/{tmp_filename}",
                "sha256": sha256_hash,
                "size_mb": size_mb,
            })

            logger.info(
                f"[RPO-WRITE-SUCCESS] writer={WRITER_ID} | seq_id={current_seq} | "
                f"file={tmp_filename} ({size_mb} MB) | "
                f"sha256={sha256_hash[:16]}... | "
                f"duration={upload_duration:.2f}s | HTTP {code}"
            )

            # Read-back and corruption verification
            if verify_download:
                remote_path = f"{folder_prefix}/{tmp_filename}"
                download_and_verify_checksum(remote_path, sha256_hash, token)

        else:
            state["seq_id"] -= 1  # Rollback sequence for retry
            if state["outage_start"] is None:
                state["outage_start"] = datetime.now(timezone.utc)
                logger.warning(
                    f"[RTO-OUTAGE-START] ⚠️ Upload failed (HTTP {code}) at {state['outage_start'].isoformat()}"
                )
            else:
                logger.warning(f"[AVAILABILITY] FileBrowser upload failed (HTTP {code}) during outage")

        # Cleanup local temporary file
        if config.get("CLEAN_TMP", True) and os.path.exists(tmp_filepath):
            try:
                os.remove(tmp_filepath)
            except Exception as e:
                logger.debug(f"Could not remove {tmp_filepath}: {e}")

        time.sleep(delay_sec)

    if cooldown_minutes > 0 and not stop_requested:
        logger.info(f"🕒 Cooling down for {cooldown_minutes} minute(s)...")
        time.sleep(cooldown_minutes * 60)

    return token


# ─────────────────────────────────────────────
# Main Loop
# ─────────────────────────────────────────────
if __name__ == "__main__":
    logger.info(f"🌐 FileBrowser RDR Data Writer starting as '{WRITER_ID}'. Target: {BASE_URL}")
    config = load_config()

    state = {
        "seq_id": 0,
        "outage_start": None,
        "last_successful_upload_time": None,
        "uploaded_records": [],
    }

    token = get_api_token(config)
    iteration = 1

    while not stop_requested:
        config = load_config()
        total_iters = config.get("ITERATIONS", 0)

        # Health & Auth loop
        if not token or not check_health():
            if state["outage_start"] is None:
                state["outage_start"] = datetime.now(timezone.utc)
                logger.warning(f"[RTO-OUTAGE-START] ⚠️ FileBrowser unreachable at {state['outage_start'].isoformat()}")

            while not stop_requested:
                if check_health():
                    token = get_api_token(config)
                    if token:
                        logger.info("[AUTH] ✅ FileBrowser reconnected & authenticated.")
                        break
                time.sleep(5)

        # Paused mode
        if total_iters == -1:
            logger.info("💤 Paused (ITERATIONS=-1). Checking again in 30s...")
            time.sleep(30)
            continue

        # Infinite mode
        if total_iters == 0:
            while not stop_requested:
                token = upload_cycle(token, state, config)
                iteration += 1
            break

        # Finite mode
        while iteration <= total_iters and not stop_requested:
            logger.info(f"🚀 Starting iteration {iteration}/{total_iters}")
            token = upload_cycle(token, state, config)
            iteration += 1

        logger.info(f"✅ Completed {total_iters} iteration(s).")
        break

    logger.info(
        f"🛑 FileBrowser Data Writer '{WRITER_ID}' stopped cleanly. Total uploaded={len(state['uploaded_records'])}, "
        f"last_seq_id={state['seq_id']}"
    )
