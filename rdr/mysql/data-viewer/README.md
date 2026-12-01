# data-viewer

Small PHP web UI that shows the rows written by the RDR MySQL data writer
([`io_writer`](https://github.com/prsurve/io_writer), image `quay.io/ocsci/mysql_data_write`).
It is deployed with
[`data-viewer_all.yaml`](https://github.com/red-hat-storage/ocs-workloads/blob/master/rdr/mysql/base/data-viewer_all.yaml)
(OpenShift S2I build of this repo on the `php` image).

## Pages

| Page | Purpose |
| :--- | :--- |
| `index.php` | Paginated table of the `WORKLOAD` table (newest first), optional 5s auto-refresh. `?writer_id=<id>` shows only that writer's rows (linked from the host summary). |
| `host-summary.php` | Rows per writer/host, first/last sequence ID and missing sequence IDs (data-loss check after failover). |
| `load-data.php` | JSON endpoint used by `index.php` (`?page=N&limit=N`, limit capped at 500). |

The UI has no external (CDN) dependencies, so it works on disconnected clusters.

## Configuration (environment variables)

| Variable | Default | Description |
| :--- | :--- | :--- |
| `DV_DB_HOST` | `mysql` | MySQL host / service name |
| `DV_DB_PORT` | `3306` | MySQL port |
| `DV_DB_NAME` | `mydatabase` | Database name |
| `DV_DB_TABLE_NAME` | `WORKLOAD` | Table written by the data writer (`[A-Za-z0-9_]+`) |
| `DV_DB_USER` | `dataviewer` | DB user (created by the data writer, read-only) |
| `DV_DB_PASS` | `dataviewer` | DB password for that user |

The `dataviewer` user is created by the data writer on first start, so the
viewer shows a connection error until at least one writer pod has initialised
the database.
