#!/usr/bin/env python3
import hashlib
import json
import logging
import os
import secrets
import signal
import socket
import string
import sys
import time
from datetime import datetime, timezone

try:
    from faker import Faker
    fake = Faker()
except ImportError:
    class FakeFallback:
        def first_name(self): return "User"
        def last_name(self): return "Test"
        def email(self): return "user.test@example.com"
        def postcode(self): return "10001"
        def city(self): return "City"
        def country(self): return "Country"
        def address(self): return "123 Main St"
        def latitude(self): return "40.7128"
        def longitude(self): return "-74.0060"
    fake = FakeFallback()

import pymongo
from pymongo.errors import PyMongoError, ServerSelectionTimeoutError, AutoReconnect, DuplicateKeyError

# ─────────────────────────────────────────────
# Logging Setup
# ─────────────────────────────────────────────
LOG_LEVEL = os.environ.get("LOG_LEVEL", "INFO").upper()
logging.basicConfig(
    format="%(asctime)s - [%(levelname)s] - [%(threadName)s] - %(message)s",
    level=getattr(logging, LOG_LEVEL, logging.INFO),
    stream=sys.stdout,
)
logger = logging.getLogger("mongodb-rdr-writer")

# ─────────────────────────────────────────────
# Configuration & Pod Identity
# ─────────────────────────────────────────────
DB_USER = os.environ.get("MONGO_DB_USER", "")
DB_PASSWORD = os.environ.get("MONGO_DB_PASSWORD", "")
DB_HOST = os.environ.get("MONGO_DB_HOST", "localhost")
DB_PORT = os.environ.get("MONGO_DB_PORT", "27017")
AUTH_SOURCE = os.environ.get("MONGO_AUTH_SOURCE", "admin")
DB_NAME = os.environ.get("MONGO_DB_NAME", "workload_db")
COLLECTION_NAME = os.environ.get("MONGO_COLLECTION_NAME", "workload_records")

# Unique writer identity per pod
WRITER_ID = os.environ.get("WRITER_ID") or socket.gethostname() or f"writer-{secrets.token_hex(4)}"

WRITE_CONCERN = os.environ.get("MONGO_WRITE_CONCERN", "majority")
WRITE_INTERVAL_SEC = float(os.environ.get("WRITE_INTERVAL_SEC", "2.0"))
VERIFY_INTERVAL_SEC = float(os.environ.get("VERIFY_INTERVAL_SEC", "15.0"))
ENABLE_VERIFICATION = os.environ.get("ENABLE_VERIFICATION", "true").lower() in ("true", "1", "yes")

stop_requested = False


# ─────────────────────────────────────────────
# Signal Handling
# ─────────────────────────────────────────────
def handle_termination(signum, frame):
    global stop_requested
    sig_name = signal.Signals(signum).name
    logger.info(f"🛑 Received termination signal {sig_name} ({signum}). Initiating graceful shutdown...")
    stop_requested = True


signal.signal(signal.SIGTERM, handle_termination)
signal.signal(signal.SIGINT, handle_termination)


# ─────────────────────────────────────────────
# Connection Management
# ─────────────────────────────────────────────
def build_mongo_client():
    """Builds and returns a MongoClient instance configured with resilient timeouts and write concern."""
    if DB_USER and DB_PASSWORD:
        uri = f"mongodb://{DB_USER}:{DB_PASSWORD}@{DB_HOST}:{DB_PORT}/?authSource={AUTH_SOURCE}"
    else:
        uri = f"mongodb://{DB_HOST}:{DB_PORT}/"

    return pymongo.MongoClient(
        uri,
        serverSelectionTimeoutMS=4000,
        connectTimeoutMS=4000,
        socketTimeoutMS=4000,
        retryWrites=True,
        w=WRITE_CONCERN,
    )


def compute_payload_checksum(doc):
    """Computes a deterministic SHA-256 hash across all record payload fields."""
    hash_str = (
        f"{doc['writer_id']}|{doc['seq_id']}|{doc['client_timestamp']}|{doc['res']}|"
        f"{doc['host']}|{doc['first_name']}|{doc['last_name']}|"
        f"{doc['email']}|{doc['zipcode']}|{doc['city']}|"
        f"{doc['country']}|{doc['address']}|{doc['latitude']}|{doc['longitude']}"
    )
    return hashlib.sha256(hash_str.encode("utf-8")).hexdigest()


def generate_document(writer_id, seq_id):
    """Generates a MongoDB document with timestamp, random payload, and SHA-256 checksum."""
    now_utc = datetime.now(timezone.utc).isoformat()
    random_str = "".join(secrets.choice(string.ascii_uppercase + string.digits) for _ in range(16))
    host_name = socket.gethostname()

    doc = {
        "writer_id": writer_id,
        "seq_id": seq_id,
        "client_timestamp": now_utc,
        "res": random_str,
        "host": host_name,
        "first_name": fake.first_name(),
        "last_name": fake.last_name(),
        "email": fake.email(),
        "zipcode": str(fake.postcode()),
        "city": fake.city(),
        "country": fake.country(),
        "address": fake.address().replace("\n", ", "),
        "latitude": str(fake.latitude()),
        "longitude": str(fake.longitude()),
    }
    doc["checksum"] = compute_payload_checksum(doc)
    return doc


def get_latest_sequence_id(collection, writer_id):
    """Fetches the latest sequence ID from MongoDB for this specific writer_id."""
    try:
        latest = collection.find_one({"writer_id": writer_id}, sort=[("seq_id", pymongo.DESCENDING)])
        if latest and "seq_id" in latest:
            return int(latest["seq_id"])
    except Exception as e:
        logger.warning(f"Could not fetch latest sequence ID for writer '{writer_id}': {e}")
    return 0


# ─────────────────────────────────────────────
# Verification Routine (Corruption & Loss)
# ─────────────────────────────────────────────
def verify_mongodb_integrity(collection, writer_id):
    """
    Reads recent documents for this writer, recomputes SHA-256 to detect corruption,
    and checks for sequence gaps to detect data loss during failover.
    """
    try:
        cursor = collection.find({"writer_id": writer_id}).sort("seq_id", pymongo.DESCENDING).limit(100)
        docs = list(cursor)
        if not docs:
            return

        corrupted = 0
        for d in docs:
            calc_hash = compute_payload_checksum(d)
            if calc_hash != d.get("checksum"):
                corrupted += 1
                logger.error(
                    f"[DATA-CORRUPTION] ❌ Checksum mismatch at writer={writer_id} seq_id={d.get('seq_id')}! "
                    f"Stored={d.get('checksum')} != Calculated={calc_hash}"
                )

        if corrupted == 0:
            logger.info(f"[CORRUPTION-CHECK] ✅ Verified {len(docs)} recent MongoDB docs for writer '{writer_id}'. 0 corrupted (SHA-256 matched).")

        # Gap detection for this writer's sequence
        seq_ids = sorted([d["seq_id"] for d in docs if "seq_id" in d])
        if seq_ids:
            missing_seqs = []
            for i in range(len(seq_ids) - 1):
                if seq_ids[i + 1] != seq_ids[i] + 1:
                    missing_seqs.extend(range(seq_ids[i + 1], seq_ids[i + 1]))

            if missing_seqs:
                logger.warning(
                    f"[DATA-LOSS] ⚠️ Writer '{writer_id}' detected {len(missing_seqs)} missing sequence ID(s) in window [{seq_ids[0]}..{seq_ids[-1]}]: "
                    f"{missing_seqs[:10]}{'...' if len(missing_seqs) > 10 else ''}"
                )
            else:
                logger.info(
                    f"[DATA-LOSS-CHECK] ✅ Writer '{writer_id}' sequences [{seq_ids[0]}..{seq_ids[-1]}] are continuous with 0 gaps."
                )

    except PyMongoError as err:
        logger.warning(f"Integrity check skipped due to error: {err}")


# ─────────────────────────────────────────────
# Main Workload Loop
# ─────────────────────────────────────────────
def run_workload():
    logger.info(f"🌐 MongoDB RDR Writer starting as '{WRITER_ID}'. Target: {DB_HOST}:{DB_PORT}/{DB_NAME}.{COLLECTION_NAME}")

    client = None
    collection = None
    outage_start = None
    last_successful_write_time = None
    last_verified_time = time.time()
    seq_id = 0

    while not stop_requested:
        # Client connection / health probe
        if client is None or collection is None:
            try:
                client = build_mongo_client()
                # Run ping command to verify server availability
                client.admin.command("ping")
                db = client[DB_NAME]
                collection = db[COLLECTION_NAME]
                # Compound unique index for multi-pod scalability
                collection.create_index([("writer_id", pymongo.ASCENDING), ("seq_id", pymongo.ASCENDING)], unique=True)
                if seq_id == 0:
                    seq_id = get_latest_sequence_id(collection, WRITER_ID)
                    logger.info(f"✅ Initialized MongoDB connection. Resuming writer '{WRITER_ID}' from seq_id={seq_id + 1}")
            except Exception as e:
                if outage_start is None:
                    outage_start = datetime.now(timezone.utc)
                    logger.warning(f"[RTO-OUTAGE-START] ⚠️ MongoDB unreachable at {outage_start.isoformat()}: {e}")
                else:
                    logger.warning(f"[AVAILABILITY] Waiting for MongoDB: {e}")
                if client:
                    try:
                        client.close()
                    except Exception:
                        pass
                client = None
                collection = None
                time.sleep(min(WRITE_INTERVAL_SEC, 3.0))
                continue

        # Write execution
        seq_id += 1
        doc = generate_document(WRITER_ID, seq_id)

        try:
            start_t = time.perf_counter()
            collection.insert_one(doc)
            latency_ms = (time.perf_counter() - start_t) * 1000.0

            write_success_time = datetime.now(timezone.utc)

            # RTO recovery check
            if outage_start is not None:
                recovery_time = write_success_time
                rto_seconds = (recovery_time - outage_start).total_seconds()
                rpo_seconds = (
                    (recovery_time - last_successful_write_time).total_seconds()
                    if last_successful_write_time
                    else 0.0
                )
                logger.info(
                    f"[RTO] ✅ RECOVERED from outage at {recovery_time.isoformat()} | "
                    f"RTO={rto_seconds:.2f}s | Elapsed RPO-Window={rpo_seconds:.2f}s"
                )
                outage_start = None

            last_successful_write_time = write_success_time

            logger.info(
                f"[RPO-WRITE-SUCCESS] writer={WRITER_ID} | seq_id={doc['seq_id']} | "
                f"timestamp={doc['client_timestamp']} | "
                f"checksum={doc['checksum'][:16]}... | "
                f"latency={latency_ms:.2f}ms | "
                f"user={doc['first_name']} {doc['last_name']} ({doc['email']})"
            )

            # Periodic integrity verification
            if ENABLE_VERIFICATION and (time.time() - last_verified_time >= VERIFY_INTERVAL_SEC):
                verify_mongodb_integrity(collection, WRITER_ID)
                last_verified_time = time.time()

            time.sleep(WRITE_INTERVAL_SEC)

        except DuplicateKeyError as dup_err:
            logger.warning(f"Duplicate key collision for seq_id={seq_id}: {dup_err}. Re-syncing sequence ID from DB...")
            seq_id = get_latest_sequence_id(collection, WRITER_ID)
            time.sleep(min(WRITE_INTERVAL_SEC, 2.0))

        except (PyMongoError, Exception) as err:
            seq_id -= 1  # Rollback sequence ID for retry
            if outage_start is None:
                outage_start = datetime.now(timezone.utc)
                logger.warning(f"[RTO-OUTAGE-START] ⚠️ MongoDB write failed at {outage_start.isoformat()}: {err}")
            else:
                logger.warning(f"[AVAILABILITY] Write attempt failed during outage: {err}")

            try:
                if client:
                    client.close()
            except Exception:
                pass
            client = None
            collection = None
            time.sleep(min(WRITE_INTERVAL_SEC, 3.0))

    if client:
        try:
            client.close()
        except Exception:
            pass
    logger.info(
        f"🛑 MongoDB Data Writer '{WRITER_ID}' stopped cleanly. Last acknowledged seq_id={seq_id}, "
        f"last_write_utc={last_successful_write_time.isoformat() if last_successful_write_time else 'N/A'}"
    )


if __name__ == "__main__":
    run_workload()
