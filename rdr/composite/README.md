# Composite Workload Suite

A modular Kustomize suite that deploys storage test workloads (RBD, CephFS, and optionally OpenShift Virtualization VMs) with full flexibility. It is designed for exercising OpenShift Data Foundation (ODF) Regional DR and general Ceph storage behaviour across multiple workload shapes.

---

## Selectable Deployment Overlays

You can control resource creation based on storage type (RBD vs CephFS) or virtualization availability:

| Overlay | Command | Target Storage | Includes CNV VMs? | Description |
|---|---|---|---|---|
| [`overlays/rbd`](overlays/rbd/kustomization.yaml) | `oc apply -k rdr/composite/overlays/rbd` | **RBD only** | No | Deploys only RBD workloads (Busybox, MySQL, MongoDB, FileBrowser, Multi-PVC RBD) |
| [`overlays/cephfs`](overlays/cephfs/kustomization.yaml) | `oc apply -k rdr/composite/overlays/cephfs` | **CephFS only** | No | Deploys only CephFS workloads (CephFS 5-Pod Shared Writer, Multi-PVC CephFS, MySQL, MongoDB, FileBrowser, Busybox) |
| [`overlays/core`](overlays/core/kustomization.yaml) | `oc apply -k rdr/composite/overlays/core` | **RBD + CephFS** | No | Deploys all core storage workloads across both RBD and CephFS |
| [`overlays/with-cnv`](overlays/with-cnv/kustomization.yaml) | `oc apply -k rdr/composite/overlays/with-cnv` | **RBD + CephFS + CNV** | Yes | Full suite: all core workloads plus all 3 OpenShift Virtualization VM variants |

---

## Directory Layout

```
rdr/composite/
├── README.md
├── base/
│   ├── rbd/                          # RBD workloads base
│   │   ├── busybox/                  # -> rdr/busybox/rbd/workloads/deployments/app-busybox-1
│   │   ├── mysql/                    # -> rdr/mysql/rbd/workloads/app-mysql-1
│   │   ├── mongodb/                  # -> rdr/mongodb/app-mongodb-1/resources/deployment
│   │   ├── filebrowser/              # -> rdr/file-browser/rbd/workloads/app-filebrowser-1
│   │   ├── multi-pvc-rbd/            # -> rdr/busybox/base/deployments (1 pod, 3 RBD PVCs)
│   │   └── kustomization.yaml        # aggregates all RBD workloads
│   ├── cephfs/                       # CephFS workloads base
│   │   ├── cephfs-shared-pvc/        # -> rdr/busybox/base/deployments (5 pods writing to 1 CephFS PVC)
│   │   ├── multi-pvc-cephfs/         # -> rdr/busybox/base/deployments (1 pod, 3 CephFS PVCs)
│   │   ├── mysql/                    # -> rdr/mysql/cephfs/workloads/app-mysql-1
│   │   ├── mongodb/                  # -> rdr/mongodb-cephfs/app-mongodb-1/resources/deployment
│   │   ├── filebrowser/              # -> rdr/file-browser/cephfs/workloads/app-filebrowser-1
│   │   ├── busybox/                  # -> rdr/busybox/cephfs/workloads/deployments/app-busybox-1
│   │   └── kustomization.yaml        # aggregates all CephFS workloads
│   └── kustomization.yaml            # aggregates rbd and cephfs
├── cnv/                              # OpenShift Virtualization VMs (references rdr/cnv-workload)
│   ├── vm-pvc/                       # Variant 1 overlay
│   ├── vm-dvt/                       # Variant 2 overlay
│   ├── vm-dv/                        # Variant 3 overlay
│   └── kustomization.yaml
└── overlays/
    ├── rbd/                          # Deploys ONLY RBD workloads
    ├── cephfs/                       # Deploys ONLY CephFS workloads
    ├── core/                         # Deploys ALL Core workloads (RBD + CephFS)
    └── with-cnv/                     # Deploys ALL Core + CNV
```

All existing workload bases are referenced directly in place, preserving their verified configurations, unique `-rbd` / `-cephfs` suffixes, and sha256 image pins without code duplication.

---

## Workload Matrix

### 1. RBD Workloads (`overlays/rbd`)
| Workload | Resources | Storage Class | Access Mode & Capacity |
|---|---|---|---|
| **busybox** | `Deployment/busybox-1-rbd` | `ocs-storagecluster-ceph-rbd` | `ReadWriteOnce`, 94Gi |
| **mysql** | `Deployment/mysql-rbd`, `Deployment/io-writer-mysql` (5), `Secret/mysqlsecret`, `ConfigMap/mysql-initdb`, `Service/mysql`, OpenShift `data-viewer` | `ocs-storagecluster-ceph-rbd` | `ReadWriteOnce`, 25Gi |
| **mongodb** | `Deployment/mongo-rbd`, `Deployment/io-writer-mongodb` (5), `Secret/mongo-creds`, `Service/mongodb` | `ocs-storagecluster-ceph-rbd` | `ReadWriteOnce`, 40Gi |
| **filebrowser** | `Deployment/filebrowser-rbd` (server), `Deployment/filebrowser-client`, `ConfigMap/uploader-config`, `Service/filebrowser`, `Route/filebrowser` | `ocs-storagecluster-ceph-rbd` | `ReadWriteOnce`, 94Gi |
| **multi-pvc-rbd** | `Deployment/multi-pvc-rbd-busybox-1` (1 pod mounting 3 RBD PVCs) | `ocs-storagecluster-ceph-rbd` | 3 × `ReadWriteOnce` (94Gi, 44Gi, 76Gi) |

### 2. CephFS Workloads (`overlays/cephfs`)
| Workload | Resources | Storage Class | Access Mode & Capacity |
|---|---|---|---|
| **cephfs-shared-pvc** | `Deployment/cephfs-shared-busybox-1` (**5 replicas** writing to 1 shared PVC) | `ocs-storagecluster-cephfs` | `ReadWriteMany`, 94Gi |
| **multi-pvc-cephfs** | `Deployment/multi-pvc-cephfs-busybox-1` (1 pod mounting 3 CephFS PVCs) | `ocs-storagecluster-cephfs` | 3 × `ReadWriteMany` (94Gi, 95Gi, 96Gi) |
| **busybox** | `Deployment/busybox-1-cephfs` | `ocs-storagecluster-cephfs` | `ReadWriteMany`, 94Gi |
| **mysql** | `Deployment/cephfs-mysql-cephfs`, `Deployment/cephfs-io-writer-mysql` (5) | `ocs-storagecluster-cephfs` | `ReadWriteMany`, 95Gi |
| **mongodb** | `Deployment/cephfs-mongo-cephfs`, `Deployment/cephfs-io-writer-mongodb` (5) | `ocs-storagecluster-cephfs` | `ReadWriteMany`, 95Gi |
| **filebrowser** | `Deployment/cephfs-filebrowser-cephfs`, `Deployment/cephfs-filebrowser-client` | `ocs-storagecluster-cephfs` | `ReadWriteMany`, 94Gi |

### 3. OpenShift Virtualization / CNV (`overlays/with-cnv`)
| Variant | Resources | Storage Class | Access Mode & Mode |
|---|---|---|---|
| **vm-pvc** | `VirtualMachine/cnv-pvc-vm-workload-1`, `VolumeImportSource/cnv-pvc-cirros-source`, `PersistentVolumeClaim/cnv-pvc-vm-1-pvc` | `ocs-storagecluster-ceph-rbd-virtualization` | `ReadWriteMany` / Block (20Gi) |
| **vm-dvt** | `VirtualMachine/cnv-dvt-vm-dvt-workload-1` (inline DataVolumeTemplate) | `ocs-storagecluster-ceph-rbd-virtualization` | `ReadWriteMany` / Block (20Gi) |
| **vm-dv** | `DataVolume/cnv-dv-cirros-source`, `VirtualMachine/cnv-dv-vm-dv-workload-1` | `ocs-storagecluster-ceph-rbd-virtualization` | `ReadWriteMany` / Block (20Gi) |

---

## Deployment Examples

```bash
# 1. Create target namespace
oc create namespace test-workloads

# 2. Deploy only RBD workloads
oc apply -k rdr/composite/overlays/rbd -n test-workloads

# 3. Deploy only CephFS workloads
oc apply -k rdr/composite/overlays/cephfs -n test-workloads

# 4. Deploy all core workloads (RBD + CephFS)
oc apply -k rdr/composite/overlays/core -n test-workloads

# 5. Deploy all core workloads + CNV VMs
# (prerequisite: create SSH key secret)
oc create secret generic vm-secret-1 -n test-workloads --from-file=key=$HOME/.ssh/id_rsa.pub
oc apply -k rdr/composite/overlays/with-cnv -n test-workloads

# Cleanup
oc delete -k rdr/composite/overlays/<selected-overlay> -n test-workloads
```
