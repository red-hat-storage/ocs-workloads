# ODF Regional-DR test workloads

Data-centric workloads for OpenShift Data Foundation **Regional-DR** testing. Each workload
continuously writes **sequence-numbered** data to Ceph-backed PVCs so that, after a failover to the
DR cluster, the data itself reveals **loss** (gaps in the sequence), **corruption** (checksum
mismatches) and **inconsistency** between volumes — no external check scripts, every check is logged
by an in-cluster `viewer` pod.

Each workload is an **independent app** (its own PVCs, its own `appname` label) so it can be
DR-protected and failed over on its own.

## Layout (follows `ocs-workloads/rdr` convention)

```
<workload>/
  base/
    deployments/                 # plain manifests for the Deployment flavour
      kustomization.yaml         # resources: + images: pins only
      *.yaml                     # Deployments, PVCs, Service, Secret, ConfigMap (scripts)
  rbd/
    workloads/deployments/app-<workload>-1/kustomization.yaml     # resources: [ base/deployments ]
  cephfs/
    workloads/deployments/app-<workload>-1/kustomization.yaml     # base + patch to RWX + cephfs SC
```

- **base** hardcodes the RBD defaults: `storageClassName: ocs-storagecluster-ceph-rbd`,
  `accessModes: [ReadWriteOnce]`.
- The **rbd** overlay is only `resources: [../../../../base/deployments]`.
- The **cephfs** overlay patches every PVC to `ReadWriteMany` + `ocs-storagecluster-cephfs` and
  renames `appname` to `<workload>_app_1_cephfs`.
- No `namespace:` anywhere — the namespace comes from the app destination (`-n <ns>` / Argo).
- Every resource carries `appname: <workload>_app_1`; **every PVC** carries it too — that label is
  the PVC selector for the DRPlacementControl.
- Pods have three roles (label `dr.test/role`): `server` (DB/broker), `writer` (drives I/O),
  `viewer` (reads back + logs `SUMMARY`). **All I/O is driven by pods** — there are no user-run
  scripts; the writer/viewer logic ships inside a plain ConfigMap and runs as each pod's entrypoint.
- `shared-files` is **CephFS-only** (no rbd overlay); its base PVC is already RWX + cephfs.

> This repo contains **workload manifests only**. ApplicationSets / Subscriptions / Placements /
> DRPolicy / DRPlacementControl / Namespace objects are created separately by whoever wires up GitOps
> and DR.

## OpenShift SCC note

The community images (postgres, kafka, rabbitmq, redis, python, nginx-unprivileged, curl) run as a
fixed non-root UID. On OpenShift, grant the namespace's default ServiceAccount `anyuid` **once per
namespace** before applying:

```
oc adm policy add-scc-to-user anyuid -z default -n <ns>
```

(No RBAC/SCC objects are shipped in the manifests, because they would need a hardcoded namespace.)

## Deploy

```
# RBD (ReadWriteOnce)
oc apply -k rdr/complex-workloads/<workload>/rbd/workloads/deployments/app-<workload>-1 -n <ns>

# CephFS (ReadWriteMany)
oc apply -k rdr/complex-workloads/<workload>/cephfs/workloads/deployments/app-<workload>-1 -n <ns>
```

`shared-files` has only the cephfs overlay:

```
oc apply -k rdr/complex-workloads/shared-files/cephfs/workloads/deployments/app-shared-files-1 -n <ns>
```

Render without applying with `oc kustomize <overlay-dir>`.

Watch a workload's health:

```
oc logs -n <ns> -l dr.test/role=viewer -f | grep -E 'SUMMARY|GAP|DEEPCHECK'
```

Images are pulled from quay.io (to avoid Docker Hub rate limits) and pinned by
digest in each `base/deployments/kustomization.yaml` (`images:`):
`quay.io/lib/postgres:16`, `quay.io/lib/rabbitmq:4.1-management`,
`quay.io/lib/redis:7.4`, `quay.io/lib/python:3.12-slim`,
`quay.io/curl/curl:8.11.1`, `quay.io/nginx/nginx-unprivileged:1.27-alpine`,
and `quay.io/ocsci/kafka:3.9.1` (mirror of `apache/kafka:3.9.1`, since Apache
publishes no quay image for this version).
The `quay.io/lib/*`, `quay.io/curl/*` and `quay.io/nginx/*` images are upstream
community images in registries we do not control, so the release tagging scripts
skip them — the digest pin is what makes them immutable. `quay.io/ocsci/kafka`
is in our own org, so it is re-tagged to `:release-X` like the other `ocsci`
images.

## What each workload does and writes

Every workload writes a **monotonic sequence number + a checksum** into its store, so after a
failover the viewer can quantify loss (gaps in the sequence), corruption (checksum mismatches) and
cross-volume / cross-store inconsistency.

| Workload | What it does | What it writes to the PVC(s) |
|---|---|---|
| **postgres** | Single PostgreSQL 16 DB; a writer appends sequence-numbered rows, a viewer verifies continuity + integrity. | Rows in table `dr_writes(seq PK, writer, payload, checksum=md5(payload), version, written_at, updated_at)` — ~1 KiB rows, resumes from `max(seq)`. |
| **postgres-wal** | Same DB but with **table data and WAL on separate PVCs**; one writer inserts, one rewrites random rows. | Same `dr_writes` rows on the data volume + write-ahead log on the WAL volume — exposes volumes restored to *different* points in time. |
| **kafka** | 3-broker KRaft cluster; a producer writes an ordered stream, a load pod adds throughput, a verifier checks continuity. | Kafka log segments on each broker PVC — records `"seq\|epoch\|host"` to topic `dr-test` (RF=3) + bulk ~1 KiB records to `dr-load`. |
| **rabbitmq** | Single node with a durable **quorum queue**; consumer deliberately leaves a backlog so failover has in-flight data. | Persistent (`delivery_mode=2`) sequence-numbered messages in queue `dr-test` (Mnesia + queue data on the PVC); producer/consumer keep their last-seq cursor on their own PVCs. |
| **redis** | Redis 7.4 with AOF + RDB; a writer runs a MULTI/EXEC transaction each tick. | `RPUSH dr:log "seq\|epoch_ms"`, `SET dr:last_seq`, and overwrite one of 1000 random ~1 KiB blob keys — persisted to AOF/RDB on the PVC. |
| **orders** | **Multi-tier app** (web + API + Postgres + Redis + RabbitMQ): loadgen → API → DB insert → queue publish → Redis counters → worker processes. | Order rows in **Postgres** (`ON CONFLICT DO NOTHING` + md5 checksum), order messages in a **RabbitMQ** quorum queue, and counters/cache in **Redis** — three stores that must stay consistent. |
| **shared-files** | CephFS **RWX** volume shared by 3 writer pods + a viewer (the CephFS stress case). | Per-pod files `<pod>/<seq>.dat` with an embedded sha256, plus a shared append-only log written under `flock`. |

**The multi-tier app (web + API + Postgres + Redis + RabbitMQ) is `orders`.**

## Workloads

### postgres — PostgreSQL 16, single volume
- **PVCs:** `postgres-data` (10Gi). `PGDATA` is a sub-dir, initdb `--data-checksums`.
- **Pods:** `postgres` (server) · `pg-writer` (writer) · `pg-viewer` (viewer).
- **Writes:** table `dr_writes(seq PK, writer, payload, checksum=md5(payload), version, written_at, updated_at)`;
  inserts ~1 KiB rows, resumes from `max(seq)` on restart, never skips.
- **Viewer:** `SUMMARY` = rows / min-max seq / missing (+gap ranges) / last-write age / `in_recovery` /
  checksum failures / db size; periodic `DEEPCHECK` = bad-md5 count + amcheck `verify_heapam` / `bt_index_check`.
- **Tunables:** `MODE` (insert), `WRITE_INTERVAL`, `PAYLOAD_REPEAT`, `VIEW_INTERVAL`.

### postgres-wal — PostgreSQL 16, data + WAL on separate volumes
Detects data and WAL volumes restored to **different points in time**.
- **PVCs:** `pgwal-data` (10Gi) + `pgwal-wal` (5Gi, `POSTGRES_INITDB_WALDIR`). `checkpoint_timeout=30min`, `max_wal_size=3GB`.
- **Pods:** `pgwal` (server) · `pgwal-writer` (insert ~20/s, ~2 KiB) · `pgwal-updater` (MODE=update, rewrites random rows) · `pgwal-viewer`.
- **Viewer:** postgres `SUMMARY`/`DEEPCHECK` **plus** current WAL LSN and last checkpoint.
- **Tunables:** `MODE`, `WRITE_INTERVAL`, `PAYLOAD_REPEAT`, `VIEW_INTERVAL`.

### kafka — 3-broker KRaft cluster
- **PVCs:** `kafka-0-data` / `kafka-1-data` / `kafka-2-data` (10Gi each) + `kafka-verifier-state` (1Gi).
- **Pods:** `kafka-0/1/2` (servers, each own PVC + Service, `publishNotReadyAddresses: true`) ·
  `kafka-producer` (topic `dr-test`, acks=all, idempotent, resumes from last record) ·
  `kafka-load` (perf-test to `dr-load`) · `kafka-verifier` (continuity check, replays, state on own PVC) ·
  `kafka-viewer`. RF=3, min ISR=2, auto-create off, log dir in a sub-dir of the mount.
- **Viewer:** `SUMMARY` = end offset / last seq + age / leader / ISR / verifier lag / KRaft quorum status.
- **Tunables:** `WRITE_INTERVAL`, `VIEW_INTERVAL`.

### rabbitmq — single node, quorum queue
- **PVCs:** `rabbitmq-data` (5Gi) + `rabbitmq-producer-state` (1Gi) + `rabbitmq-consumer-state` (1Gi).
- **Pods:** `rabbitmq` (server, `RABBITMQ_NODENAME=rabbit@localhost`, durable quorum queue `dr-test`) ·
  `rabbitmq-producer` (persistent `delivery_mode=2`, last seq on own PVC) ·
  `rabbitmq-consumer` (consumes in order, always leaves `BACKLOG` messages in-flight, state on own PVC) ·
  `rabbitmq-viewer`.
- **Viewer:** `SUMMARY` = depth / ready / unacked / persistent / bytes / alarms.
- **Tunables:** `BACKLOG` (default 5000), `BATCH`, `WRITE_INTERVAL`, `VIEW_INTERVAL`.

### redis — Redis 7.4, AOF + RDB
- **PVCs:** `redis-data` (5Gi). `--appendonly yes --appendfsync everysec --save "60 1000"`, `requirepass`.
- **Pods:** `redis` (server) · `redis-writer` (MULTI/EXEC: `RPUSH dr:log`, `SET dr:last_seq`, SET a random ~1 KiB blob key) · `redis-viewer`.
- **Viewer:** `SUMMARY` = list length / first-last seq / missing / `dr:last_seq` matches tail / last-write age / persistence status.
- **Tunables:** `WRITE_INTERVAL`, `VIEW_INTERVAL`.

### orders — multi-tier app (postgres + redis + rabbitmq + API/worker/web)
- **PVCs:** `orders-postgres-data` (10Gi) + `orders-redis-data` (5Gi) + `orders-rabbitmq-data` (5Gi).
- **Pods:** `orders-postgres` / `orders-redis` / `orders-rabbitmq` (servers) ·
  `orders-api` (2 replicas, stateless; deps via `pip --target` initContainer into an emptyDir) ·
  `orders-worker` (consume → `NEW`→`PROCESSED`, ack after commit, reconciler re-publishes stuck orders) ·
  `orders-loadgen` (writer, order_no 1,2,3… via the API, resumes after max) ·
  `orders-viewer` · `orders-web` (nginx dashboard on 8080, proxies `/api`).
- **API:** `POST /api/orders` (insert ON CONFLICT + md5 checksum → publish w/ confirms → Redis best-effort),
  `GET /api/stats` / `/api/orders/latest` / `/healthz`.
- **Viewer:** `SUMMARY` built from `/api/stats` (db totals, missing, NEW, stuck, processed, redis drift, queue depth, checks).
- **Tunables:** `MODE`, `WRITE_INTERVAL`, `VIEW_INTERVAL`.

### shared-files — CephFS RWX shared volume (cephfs only)
- **PVCs:** `shared-files-pv-claim` (10Gi, RWX, `ocs-storagecluster-cephfs`), mounted by all pods.
- **Pods:** `shared-files-writer` (**3 replicas**, each writes `<pod>/<seq>.dat` with embedded sha256 and
  appends to a shared log under `flock`) · `shared-files-viewer`.
- **Viewer:** `SUMMARY` = files per writer / seq gaps / checksum mismatches / partial or zero-byte files.
- **Tunables:** `SMALL_FILES` (`true` = many tiny files to stress mirroring), `WRITE_INTERVAL`, `VIEW_INTERVAL`.

> A later `base/statefulsets/` + `*/workloads/statefulsets/` flavour can be added alongside the
> existing `base/deployments/` without disturbing these overlays.
