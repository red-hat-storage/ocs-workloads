## Prerequisites

#### CNV (VM) workloads: `vm-secret-1`

Every VM under `rdr/cnv-workload/` references `accessCredentials.sshPublicKey.source.secret.secretName: vm-secret-1`,
but this repo does not define that Secret. It must exist in the workload namespace **before** deploying any CNV workload,
otherwise the VM will fail to start. The Secret must hold an SSH **public** key under the key `key`:

```
oc create secret generic vm-secret-1 --from-file=key=$HOME/.ssh/id_rsa.pub -n <workload-namespace>
```

Do not commit a real key to this repo.

## Repository layout

```
rdr/
├── busybox/
│   ├── base/                         # shared Deployments / StatefulSets (kustomize bases)
│   ├── {rbd,cephfs}/
│   │   ├── workloads/{deployments,statefulsets}/app-busybox-N/   # kustomize roots (what the Applications deploy)
│   │   ├── appset/{deployments,statefulsets}/                    # ApplicationSet + Placement
│   │   ├── subscription_with_placement/{deployments,statefulsets}/app-busybox-N/subscriptions/
│   │   ├── subscription_with_placementrule/app-busybox-N/subscriptions/
│   │   └── custom_sc_resources/app-busybox-1/
│   ├── mix-workload/{workloads,appset,subscription_with_placement}/
│   └── scripts/                      # IO / integrity scripts baked into the workload image
├── cnv-workload/{vm-pvc,vm-dv,vm-dvt}/
│   ├── vm-resources/vm-workload-N/   # VM manifests (vm-pvc also has vm-custom-sc-resources/)
│   ├── appset/{vm-appset-1,vm-appset-push-1,vm-appset-pull-1}/
│   └── subscription/vm-sub-1/ (vm-pvc also vm-subscription-1/)
├── mysql/{rbd,cephfs}/{workloads/app-mysql-N,appset}/   # base in mysql/base/
├── mongodb/app-mongodb-1/resources/deployment/          # RBD
├── mongodb-cephfs/app-mongodb-1/resources/deployment/   # CephFS
├── file-browser/{rbd,cephfs}/workloads/app-filebrowser-1/   # base in file-browser/base/
└── container_image/{busybox,cnv}/    # Dockerfiles for the workload images
```

## Coverage

`x` = manifests exist in this repo, `-` = not provided. "AppSet push" is the regular
ApplicationSet (Argo CD pushes to the managed cluster); "AppSet pull" is the `vm-appset-pull-1` AppSet (same definition as push; no OCM pull-model annotations).
Only the CNV workloads have a dedicated pull AppSet.

| Workload | Storage | AppSet push | AppSet pull | Subscription |
|----------|---------|:-----------:|:-----------:|:------------:|
| busybox Deployments (`app-busybox-1..6`) | RBD | x (1-6) | - | x (Placement 1-6, PlacementRule 1-6) |
| busybox Deployments (`app-busybox-1..4`) | CephFS | x (1-4) | - | x (Placement 1-4, PlacementRule 1-4) |
| busybox StatefulSet (`app-busybox-1`) | RBD | x | - | x (Placement) |
| busybox StatefulSet (`app-busybox-1`) | CephFS | x | - | x (Placement) |
| busybox mix-workload (RBD + CephFS PVCs) | RBD + CephFS | x | - | x (Placement) |
| mysql (`app-mysql-1..3`) | RBD | x | - | - |
| mysql (`app-mysql-1..3`) | CephFS | x | - | - |
| mongodb (`app-mongodb-1`) | RBD | - | - | - |
| mongodb-cephfs (`app-mongodb-1`) | CephFS | - | - | - |
| file-browser (`app-filebrowser-1`) | RBD | - | - | - |
| file-browser (`app-filebrowser-1`) | CephFS | - | - | - |
| cnv vm-pvc / vm-dv / vm-dvt | RBD (virtualization SC) | x (`vm-appset-1`, `vm-appset-push-1`) | x (`vm-appset-pull-1`) | x |

mongodb, mongodb-cephfs and file-browser only provide the kustomize workload roots; they have no
AppSet or Subscription wrappers in this repo.


## Container Images Used by RDR Workloads

All images are pinned by digest in the `kustomization.yaml` `images:` blocks (the tag
shown in the manifests is only metadata; the digest is what gets deployed). On a
release, `tag_images.sh` copies each digest to `:release-X` and `create_rdr_release.sh`
rewrites the manifests to that tag (see `RDR_RELEASE_GUIDE.md`).

| Image | Used by | Purpose | Built from |
|---|---|---|---|
| `quay.io/ocsci/rdr-ocs-workload` | `busybox` (deployments, statefulsets) | Main busybox workload image | Not built by CI |
| `quay.io/ocsci/busybox` | `busybox` workloads 3-5, init containers of `mysql` and `mongodb` / `mongodb-cephfs` | Utility image (wait-for-service init containers) | Not built by CI |
| `quay.io/ocsci/mysql` | `mysql` | MySQL database server | Not built by CI |
| `quay.io/ocsci/mysql_data_write` | `mysql` (I/O writer) | Resilient data writer that keeps inserting rows into MySQL | `rdr/container_image/mysql`, built by CI |
| `quay.io/ocsci/mongodb_rdr` | `mongodb`, `mongodb-cephfs` | MongoDB database server | Not built by CI |
| `quay.io/ocsci/mongodb_data_write` | `mongodb`, `mongodb-cephfs` (I/O writer) | Resilient data writer that keeps inserting documents into MongoDB | `rdr/container_image/mongodb`, built by CI |
| `quay.io/ocsci/filebrowser` | `file-browser` (server) | File Browser web UI | Not built by CI |
| `quay.io/ocsci/filebrowser_data_write` | `file-browser` (client) | Resilient data writer that uploads files to File Browser and verifies their checksums | `rdr/container_image/filebrowser`, built by CI |
| `quay.io/ocsci/cirros-dd` | `cnv-workload` (VM containerDisk, `url: docker://...@sha256:...`) | Cirros VM disk image used by CNV VM workloads | `rdr/container_image/cnv` (`build.sh`, CirrOS 0.6.3), built manually |

Not a registry image: the MySQL `data-viewer` (PHP web UI) is built in-cluster by an
OpenShift `BuildConfig` from `rdr/mysql/data-viewer` in this repo, using the
`openshift/php:7.4-ubi8` builder image. On a release branch its git `ref` is switched
from `master` to the release branch by `create_rdr_release.sh`.

### Building the data-writer images

`.github/workflows/build_rdr_containers.yaml` builds `mysql_data_write`,
`mongodb_data_write` and `filebrowser_data_write` (linux/amd64, arm64, ppc64le, s390x)
and pushes them to `quay.io/ocsci` using the `QUAY_USER` / `QUAY_SECRET` repository
secrets. Tags are never `latest`; they look like `master-<sha>`, `sha-<sha>` and
`master-<yyyymmdd>`. After a new build, update the `digest:` in the matching
`kustomization.yaml` to roll the new image out.

## Creating a Release

Run from the repository root, on `master`:

```bash
./tag_images.sh -t release-X.Y            # copy pinned digests to :release-X.Y on quay.io
./verify_images.sh -t release-X.Y         # confirm the tags exist
./create_rdr_release.sh -b release-X.Y -d # preview the manifest changes
./create_rdr_release.sh -b release-X.Y -p # create and push the release branch
```

See [`RELEASE_WORKFLOW.md`](../RELEASE_WORKFLOW.md) for a quick reference and
[`RDR_RELEASE_GUIDE.md`](../RDR_RELEASE_GUIDE.md) for the full guide.
