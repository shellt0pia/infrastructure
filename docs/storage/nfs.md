# NFS storage

Temporary document: the plan of the two NFS items of the [Storage](../roadmap.md#storage) section of the roadmap, step by step, as in [cluster-tools](../cluster-tools.md). Each step writes its decisions in the topic documents and ticks its item of the roadmap in the same commit ([AGENTS.md](../../AGENTS.md#do-not)). This document is deleted after the last step.

## Steps

| Step | Roadmap items | Why in this order | Status |
| --- | --- | --- | --- |
| [1](#1-static-nfs-volumes) | Access to the existing shares of the NAS | Checks NFS, the network and the Talos mounts without a CSI driver. | Done; access checked with the first applications |
| [2](#2-dynamic-nfs-volumes) | A CSI driver for the data of Immich and Nextcloud | Once the NFS path works: the driver adds the provisioning of the datasets and exports, not another storage backend. | TNS CSI deployed (0.24.0) |
| [3](#3-monitoring-and-administration) | Metrics, dashboards, kubectl plugin | Before the tests: the failures must be visible. Part of the second roadmap item. | Done; `TNSCSIVolumeOperationErrors` to check |
| [4](#4-validation-and-recovery) | Checks of the CSI, recovery and backups | Before moving the data of the applications. Part of the second roadmap item. | Tested on 2026-12-01; NAS restart, chart upgrade, rebuild and Zerobyte left |

## 1. Static NFS volumes

### Today

- TrueNAS SCALE 25.10.8, ZFS datasets on the NAS. The existing shares are managed on the NAS, independently of Kubernetes.
- Piraeus/LINSTOR is deployed: `replicated` (default, 2 replicas), `local`, `replicated-temporary` and the `linstor` VolumeSnapshotClass (default). The snapshot-controller is already deployed ([storage](README.md#decisions)). None of this changes.
- The [runbook](runbook.md#mounting-a-nas-share) defines the static PV and PVC pattern. NFS 4.2, one PV per share and per namespace, explicit binding in both directions, `storageClassName: ""` and `Retain`. No CSI needed for these shares.
- Talos has `nfsrahead`; the [check](../nodes/runbook.md#checking-the-nfs-read-ahead) waits for an NFS volume mounted by a pod.
- The [network](../network/README.md#nas-no-asymmetric-path): the NAS has an interface on the nodes subnet; its default routes stay on its main interface. The [nodes subnet](../network/README.md#nodes-subnet) is the source of the mounts, not the pod or Service networks.

### Decisions

- Keep the static NFS PVs for datasets that already hold files (media, mail/calendar archives, external libraries of Immich). Nothing in Kubernetes creates or deletes these datasets. The PV capacity is required by Kubernetes, not a quota on the NAS.
- A share that an application only reads is mounted read-only. For an external library of Immich, this is the default unless an application feature needs writes.
- The two patterns are separate: static PVs for existing shares, dynamic PVCs for storage owned by an application. No adoption of the static shares by the CSI, and no inline `nfs` volume (`restricted` [Pod Security](../cluster/README.md#pod-security)).
- Keep the permissions of the existing exports: Mapall User `nfsnobody` and a Mapall Group with write access to the share ([runbook](runbook.md#mounting-a-nas-share)). The server maps client credentials to these identities; the pod's UID/GID need not match them. Check actual access and ownership in the pod; do not assume that `fsGroup` changes the NAS permissions. No `hostUsers: false` (no idmapped mounts on NFS).
- Validate with the disposable export `nas-01-dmz.shelltopia.net:/mnt/vault/kube-test` before migrating services. It was created with the Kubernetes hosts authorized, then removed after the test (2026-11-30). Its intended Mapall User is `nfsnobody` (UID `65534`), its Mapall Group `dataset-media` (GID `4002`). The test pod uses UID/GID `65534:65534`.

### Shares and test

The two existing exports are intended for the future applications, not for the disposable test. A PV binds one PVC in one namespace: if consumers use different namespaces, each namespace needs its own PV/PVC for the same export.

| Export on `nas-01-dmz.shelltopia.net` | Consumers | Access |
| --- | --- | --- |
| `/mnt/vault/media` | Media stack, including Sonarr, SABnzbd and Plex; PVC `media` in `media` | Mostly read/write; Plex currently mounts its library directories read-only. |
| `/mnt/vault/backups/groupware` | mbsync (`emails`), vdirsyncer (`calendars`, `contacts`); PVC `groupware` in `backups` | Separate directories; access to confirm at migration. |
| `/mnt/vault/kube-test` | Disposable test only | Read/write and read-only checked on kube-03 ([test](bootstrap.md#4-static-nfs-test)); removed from the NAS. |

The existing media hierarchy has `root:dataset-media` directories with mode `0750` for `media` and `media/library`, and `0775` for `media/library/books`. The test export reproduces this layout; its writable directory is `library/books`. The mapped group can traverse the first two directories but cannot write there. Test writes in the group-writable child, not at the export root.

The FQDN has an AAAA record only. The existing exports authorize the Kubernetes nodes by host. The kube-03 test mounted over IPv6; the NAS answers through its interface on the nodes subnet ([network](../network/README.md#nas-no-asymmetric-path)). The group mapped by the groupware export is to confirm.

### Plan

- [x] **NAS.** The user created the test dataset and export and authorized the nodes. The kube-03 mount used IPv6, answered through the nodes subnet interface of the NAS. NFSv4 uses TCP 2049.
- [x] **Test.** Run the ephemeral PV, PVC and pod in [bootstrap](bootstrap.md#4-static-nfs-test). Check binding, mapped permissions, read/write and read-only mounts, NFS 4.2 and read-ahead. Deleting the test PV must not touch the dataset.
- [x] **Deploy and document.** The two Flux-managed PV/PVC pairs are ready; check their binding once deployed. Update [bootstrap](bootstrap.md), [storage](README.md#status), [evaluations](evaluations.md#open-points) and the first NFS item of the [roadmap](../roadmap.md#storage) once verified.

## 2. Dynamic NFS volumes

### Starting point

The second NFS item of the roadmap names `truenas-csi` or `democratic-csi` for Immich and Nextcloud. Their data should stay on the NAS, but a deployment of an application should not need a dataset and an export created by hand first. A PVC declares the size; the CSI provisions a dataset and an export on TrueNAS, and the node plugin mounts it.

| Data | Storage |
| --- | --- |
| Databases (CNPG for Immich and Nextcloud) | `local` |
| Application state that needs block storage | `replicated` |
| Immich uploads and library managed by Immich, Nextcloud `data` | Dynamic NFS PVCs |
| Existing media, external libraries, archives | Static NFS PVs |

A NAS is still one failure domain. ZFS redundancy and snapshots do not give the availability of the replicated LINSTOR volumes. No PostgreSQL data directory on NFS ([Immich requirements](https://docs.immich.app/install/requirements/)).

### Upstream

| Driver | NFS provisioning | Notes |
| --- | --- | --- |
| [TNS CSI](https://github.com/fenio/tns-csi) (`tns.csi.io`) | One ZFS dataset and export per volume, through the WebSocket API | CSI snapshots, clones, expansion, ZFS properties, volume adoption, kubectl plugin, web dashboards, metrics, Grafana. Upstream explicitly calls it early development, not production-ready. |
| [TrueNAS CSI](https://github.com/truenas/truenas-csi) (`csi.truenas.io`) | One ZFS dataset and export per volume, through the WebSocket API | Official driver, TrueNAS 25.10+, CSI snapshots, clones, expansion, ZFS properties, scheduled snapshots, Prometheus metrics and a Grafana dashboard. The fallback if TNS CSI does not pass the tests. |
| [democratic-csi](https://github.com/democratic-csi) | One ZFS dataset and export per volume with the TrueNAS ZFS NFS driver | Older, mature project; supports several backends and TrueNAS generations. More configuration choices (API and/or SSH, depending on the driver). No need for the other backends here. |
| [csi-driver-nfs](https://github.com/kubernetes-csi/csi-driver-nfs) (`nfs.csi.k8s.io`) | A directory per volume under an existing export | No NAS API credentials, simpler driver, but no per-PVC ZFS dataset, native ZFS quota, snapshot or clone. Its directory-level snapshots are not ZFS snapshots. |

Both TrueNAS-specific drivers fit 25.10.8. The [comparison of TNS CSI](https://github.com/fenio/tns-csi) is useful for the workflow differences, not as the source of the current features of the official driver: its NFS, metrics, Grafana and NVMe-oF support are in its own README and [chart](https://github.com/truenas/truenas-csi/tree/master/charts/truenas-csi).

TNS CSI upstream documents Talos compatibility and CSI sanity and integration tests. Its README also says the auxiliary compatibility/stress workflows are disabled pending their migration. These are not tests of this cluster, its exact Talos version, its SELinux policy or the selected chart release.

### Answers

1. **Driver:** TNS CSI, subject to the tests of [step 4](#4-validation-and-recovery). The kubectl plugin, inventory dashboards and adoption of retained volumes are the advantages over the official driver. Metrics alone are no longer a differentiator. The official driver is the fallback, not a second driver to deploy alongside TNS CSI.
2. **Protocol:** NFS only. Neither iSCSI, NVMe-oF nor SMB used; LINSTOR already provides the block storage. One ZFS dataset per PVC for quotas, snapshots and independent recovery, rather than the subdirectories of `csi-driver-nfs`.
3. **Class:** one class, `truenas-nfs`, for Immich and Nextcloud, not default (`replicated` stays so), `Retain`, `Immediate`, expansion allowed, NFS 4.2 with hard mounts. `ReadWriteMany` where the application needs shared access; it does not make concurrent application writers safe. No CSI snapshots and no VolumeSnapshotClass: they need the Full Admin role on TrueNAS (answer 7), and would not help a recovery: the `VolumeSnapshot`s go with the cluster, the ZFS snapshots with the NAS. Rollbacks use the snapshots of the NAS ([recovery](#recovery-decisions)).
4. **Datasets:** under `vault/workloads/kubernetes/tns.csi.io/nfs`, separate from the existing shares, encrypted by `workloads` (inherited, no `encryption` in the class). One dataset per PVC, named `<namespace>_<pvc>` (`nameTemplate`; `_` never appears in a Kubernetes name), the dataset comment `<namespace>/<pvc>`. The driver collapses `--` into `-` and truncates the name to 63 characters, then only checks that an existing dataset carries the same name: two PVCs whose names meet after that share one dataset, silently. Keep `<namespace>_<pvc>` under 64 characters and without `--`: the `ValidatingAdmissionPolicy` `truenas-nfs-pvc-name` (`kubernetes/apps/tns-csi/tns-csi/app`) refuses the others at creation. No static dataset/export per application. `atime` off in the class; compression, `recordsize` (128K) and `sync` inherited from the parent ([NAS datasets](bootstrap.md#nas-datasets)), no deduplication. `1M` was left out despite the RAIDZ pool: little to gain on already compressed photos and videos, and the value can still be changed later on a dataset. The PVC size is the `refquota` of the dataset, not a reservation. `deleteStrategy: retain`: the driver never deletes a dataset, even for a PV switched to `Delete`; a dataset is retired by hand on the NAS.
5. **GitOps:** the OCI chart of TNS CSI (`oci://registry-1.docker.io/bfenski/tns-csi-driver`, [deployment](https://github.com/fenio/tns-csi/blob/main/docs/DEPLOYMENT.md)), through an `OCIRepository` and `HelmRelease`, not an imperative Helm install. Pin the version as in the [convention](../conventions.md#charts), Renovate follows it. Proposed namespace and application: `tns-csi/tns-csi`. The namespace is privileged for the node plugin (host mounts and mount propagation); the application namespaces stay `restricted`.
6. **Resources:** requests and memory limits of the [convention](../conventions.md#resources-and-priorities) for every container, no CPU limits. `system-node-critical` for the CSI node plugin; `system-cluster-critical` proposed for the controller as for the storage controllers. Check the defaults and sidecars in the render, then the usage in VictoriaMetrics and Goldilocks.
7. **Secrets:** one TrueNAS API key for the driver, used through `wss://` with certificate verification. The item `nas-01-tns-csi` proposed in the `kubernetes` vault, synced through an `ExternalSecret` and the `onepassword` ClusterSecretStore ([secrets](../conventions.md#secrets)). Never a key in Helm values or a command line. The role is Sharing Admin: the web UI of TrueNAS 25.10 only assigns Read-only Admin, Sharing Admin or Full Admin, not the finer roles of the middleware. Sharing Admin covers the datasets and the exports (`DATASET_WRITE`, `SHARING_WRITE`), not the snapshots (`SNAPSHOT_WRITE`, `SNAPSHOT_DELETE`) nor the deletion of a dataset (`DATASET_DELETE`). A role is not limited to the CSI datasets: the key can export any dataset of the NAS, and every node holds it (environment of the node plugin).
8. **Network:** API access from the CSI components that need it, by FQDN, not from the application pods. An egress policy as in the [convention](../conventions.md#network-policies) for pod-networked components; inspect `hostNetwork` and the host policy for the node plugin. NFS data traffic from the nodes to the NAS. The generated exports allow the nodes subnet only, not every host. API availability and NFS availability are different: the tests check both.

### StorageClass

Generated by the chart (`storageClasses` of the HelmRelease), rendered with 0.24.0:

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: truenas-nfs
provisioner: tns.csi.io
parameters:
  protocol: "nfs"
  pool: "vault"
  server: "nas-01-dmz.shelltopia.net"
  parentDataset: "workloads/kubernetes/tns.csi.io/nfs"
  deleteStrategy: "retain"
  nameTemplate: "{{ .PVCNamespace }}_{{ .PVCName }}"
  commentTemplate: "{{ .PVCNamespace }}/{{ .PVCName }}"
  nfsNetworks: "fd38:4c4d:8f66:f::/64"
  zfs.atime: "off"
allowVolumeExpansion: true
reclaimPolicy: Retain
volumeBindingMode: Immediate
mountOptions:
  - vers=4.2
  - hard
```

`parentDataset` is relative to the pool ([deployment](https://github.com/fenio/tns-csi/blob/main/docs/DEPLOYMENT.md)). The `parameters` of a StorageClass are immutable: a change fails the Helm upgrade until the class is deleted by hand (no effect on the existing PVs and datasets), then Helm creates it again. The `nameTemplate`, `deleteStrategy` and `zfs.*` parameters only apply to the datasets created afterwards.

The driver exports each dataset with `maproot` `root:wheel` (no root squash), and the `CSIDriver` has `fsGroupPolicy: File`: the kubelet changes the owner of the volume to the `fsGroup` of the pod, recursively. Use `fsGroupChangePolicy: OnRootMismatch` for the large volumes (Immich library). Without an `fsGroup`, the root of a new dataset stays `0:0` `0755` and a non-root pod cannot write ([0.23.0 trial](#trial-with-0230)).

NFS `AUTH_SYS` trusts the client: the exports accept the nodes subnet, and only require a source port under 1024 (the TrueNAS default, no `insecure`). Any process of a node that can bind one (root, `NET_BIND_SERVICE` or `NET_RAW`) reads and writes every export as any user, root included, the static shares too. That covers every `hostNetwork` pod running as root, only possible in a `privileged` namespace or in `kube-system` ([Pod Security](../cluster/README.md#pod-security)): never `hostNetwork` for an application.

### Questions

- **Permissions.** Can one class serve both applications with their intended UIDs/GIDs, or does each need its own export mapping or dataset ownership? Check the NFS parameters of the pinned release, root squashing, ACLs, `fsGroupPolicy` and the actual owner seen in the pod. Do not give every client root access to make `chown` work. NFS `AUTH_SYS` trusts the client; network and server permissions matter more than the PVC access mode. Answer (2026-12-01): one class serves both. The kubelet gives the volume to the `fsGroup` of the pod (`fsGroupPolicy: File`, through the `maproot` of the export), group-writable with the setgid bit; a pod of another UID and group reads the files (their mode) but cannot write ([bootstrap](bootstrap.md#permissions-and-rwx)).
- **Talos.** Does the node plugin mount the kubelet directories with the propagation Talos needs? Check SELinux on the NFS mounts and the reads/writes under `restricted` before enforcing SELinux. Answer (2026-12-01): Talos labels the NFS mounts `network_fs_t`, and its policy gives the pods no access to it, reads included. The class mounts with the `ephemeral_t` context of LINSTOR; the driver adds `nosharecache`. The mount must show it (the LINSTOR node plugin dropped it silently, [decisions](README.md#decisions)). The static shares (`media`, `groupware`) get the same option on their PVs; the kubelet mounts them, not the node plugin: check that the mount shows it with their first application. Once mounted with it, `mount.nfs` is still denied `relabelfrom` on `network_fs_t`, a gap of the Talos policy ([nodes](../nodes/evaluations.md#open-points)): harmless in permissive, blocking once enforcing. Check the `nfsrahead` setup on the CSI mounts too. Checked on 2026-12-01: the `context` on both mounts of a CSI volume (the staging mount and its bind mount into the pod), no denial left but `relabelfrom`, the read-ahead as expected ([bootstrap](bootstrap.md#permissions-and-rwx)).
- **Zerobyte volumes.** The volumes and jobs of Immich and Nextcloud on the datasets `<namespace>_<pvc>`, with their [exclusions](../backups/README.md#what-is-backed-up). Do not assume that a newly created child ZFS dataset is included in the existing parent mount of the Zerobyte container ([nas](../nas/README.md#backups-zerobyte)).
- **Secrets and TLS.** Exact API FQDN, certificate trust, minimum roles and rotation without dropping mounts; check whether the plugin needs to read the driver Secret. No access for `kubernetes_viewers` to that Secret.
- **Retention.** A PVC recreated under the same name gets its dataset back ([recovery](#recovery-decisions)); retiring a dataset after a backup is done by hand on the NAS, with its export. A released PV is not a free volume. No automatic orphan cleanup: never `kubectl tns-csi cleanup`, which also counts the PVs without a claim as orphans.

### Dynamic volumes plan

- [x] **NAS**, by the user: the parent dataset, NFS service, API account and key in 1Password, with the permissions and the TLS certificate decided above.
- [x] **Render.** Select the chart release, read its values and changelog. Render the NFS-only configuration: Secret reference, StorageClass, controller and node plugin (host paths, propagation, privileges, RBAC, priority classes, resources and metrics). No other protocol classes and no extra default class.
- [x] **Manifests.** The Flux application, namespace, `ExternalSecret`, dependencies on `external-secrets-stores` and the Prometheus CRDs when the monitors are enabled, and the policy. The StorageClass from the chart, no VolumeSnapshotClass. Local checks: `flux build`, `helm template`, kubeconform. No direct apply to the cluster.
- [x] **Deploy and check.** The Kustomization and HelmRelease `Ready`, controller available, CSI node pod and registration on each node, `tns.csi.io` registered, the class non-default. The `replicated` and `linstor` defaults unchanged. Before application PVCs, [step 3](#3-monitoring-and-administration) and [step 4](#4-validation-and-recovery). Done on 2026-11-30: `tns.csi.io` next to the LINSTOR driver on every node (`kubectl get csinode`); kubeconform passes on the rendered chart and the manifests.

## 3. Monitoring and administration

### Monitoring today

The cluster runs VictoriaMetrics (`VMAgent`, `VMSingle`, `VMAlert`), not kube-prometheus-stack. The operator converts the `ServiceMonitor` and `PodMonitor` CRDs, and `VMAgent` selects monitors of every namespace. Grafana is its own release in `observability`; its sidecars read ConfigMaps there, with `grafana_dashboard: "1"` and Prometheus data source UID `VictoriaMetrics` ([observability](../observability/README.md)). Do not widen their rights to Secrets or all namespaces for one dashboard.

### Monitoring upstream

- [TNS CSI](https://github.com/fenio/tns-csi): `controller.dashboard.enabled: true`, port 2137 by default, for the in-cluster inventory. The kubectl plugin also starts a local dashboard (`kubectl tns-csi dashboard`, port 2137).
- `grafana.dashboards.enabled: true` creates a dashboard ConfigMap. The deployment guide describes discovery by kube-prometheus-stack; here check the namespace, labels and data source references first.
- The kubectl plugin (`kubectl krew install tns-csi`) includes `summary`, `list`, `list-snapshots`, `health`, `troubleshoot <pvc>` and `dashboard`. It can discover the credentials of the driver. It also has destructive commands (`cleanup`); not used as part of normal operations.

### Monitoring answers

1. **Metrics:** enable the endpoint and the ServiceMonitor of the chart. Check its coverage of the controller, node plugin and sidecars, and whether a host port is exposed (port conflicts and the host policy). The existing scraper and converted monitors do the work, no other Prometheus instance. Monitor API health, operation errors and latency, missing scrape targets, failed provisioning and capacity where exported. The pool capacity and disks still need monitoring of TrueNAS itself ([external devices](../observability/README.md#external-devices)).
2. **Grafana:** the upstream dashboard, vendored next to the Grafana release with the data source `VictoriaMetrics` (`grafana.dashboards.enabled` would create its ConfigMap in `tns-csi`, where the sidecars do not look). Do not grant more RBAC to Grafana. Check the queries on VictoriaMetrics; Flux substitution is disabled on the ConfigMap of the dashboards.
3. **Inventory:** the controller dashboard and its read-only APIs (no handler writes, no action on the NAS) at `https://tns-csi.shelltopia.org/dashboard/`, on the `internal` Gateway with an OIDC `SecurityPolicy` for `kubernetes_admins`, in a separate Kustomization (`tns-csi-dashboard`). Cilium denies the direct connections of `VMAgent`, of the `external` Gateway proxy and of the nodes (their `hostNetwork` pods) to TCP 2137, not the scrape on TCP 8080; OIDC does not protect every in-cluster path (a `kubectl port-forward` of an administrator) ([checks](bootstrap.md#8-tns-csi-dashboard-and-metrics)). The UI is not a substitute for the access checks of Kubernetes ([OIDC](../cluster/README.md#oidc-authentication)).
4. **CLI:** the plugin on the workstation (Krew or a pinned release). Use the read-only commands for inventory and troubleshooting. Check its RBAC and how it obtains its TrueNAS credentials; a Kubernetes viewer must not gain NAS write rights by running it. No cleanup or adoption without an explicit recovery procedure.

### Monitoring plan

Done: the `ServiceMonitor` of the controller (TCP 8080), `TNSCSITrueNASDisconnected`, the dashboard vendored in the `configMapGenerator` of Grafana without its NVMe-oF panels, the route of the inventory with OIDC ([checks](bootstrap.md#8-tns-csi-dashboard-and-metrics)), the plugin pinned in `mise.toml` (`github:fenio/tns-csi`, `plugin-v*` tags) and its commands in the [runbook](runbook.md#tns-csi-inventory), the docs of [observability](../observability/README.md#alerting) and [reference](../reference.md).

- [x] **Metrics.** Done on 2026-12-01: the controller target `UP` in `VMAgent`, the rule loaded in `VMAlert`, `tns_csi_websocket_connection_status` at 1, `TNSCSITrueNASDisconnected` firing then resolved during the API interruption of [step 4](#checks). The fill of each PVC: the node plugin reports the volume stats (`kubelet_volume_stats_*`, from the `refquota`), read by the default `KubePersistentVolumeFillingUp`, which fired on the test PVC filled to its quota. The failed operations (`tns_csi_volume_operations_total{status="error"}`, seen at the retention test): `TNSCSIVolumeOperationErrors`, a claim left `Pending` otherwise alerts nothing; its [check](bootstrap.md#8-tns-csi-dashboard-and-metrics) remains. The pool capacity and disks stay with the monitoring of TrueNAS ([external devices](../observability/README.md#external-devices)).
- [x] **Grafana.** **TNS CSI Overview** with data on every panel on 2026-12-01: the connection, then the operations of the step 4 tests (creation, expansion, a failed operation). `tns_csi_volume_capacity_bytes` is only set in the memory of the controller, on a creation, reuse or expansion: lost at each restart, it was absent on 2026-12-01. The capacity panels read the requests of the `truenas-nfs` PVCs from kube-state-metrics instead (the `refquota` of their datasets): 2 GiB after the expansion of the test PVC.
- [x] **Direct paths.** Hubble shows the direct connections to TCP 2137 dropped ([checks](bootstrap.md#8-tns-csi-dashboard-and-metrics)). Done on 2026-12-01 from a node; `VMAgent` and the `external` proxy are covered by the same deny rule, not tested from their pods (an ephemeral container would stay in their spec).
- [x] **Plugin.** Done on 2026-12-01 with an administrator context: `connectivity`, `summary`, `list`, `health`, `troubleshoot <pvc>` against the test PVC, the Secret found by its label and the certificate of the NAS verified (`--insecure-skip-tls-verify=false`: the plugin skips the verification by default, [runbook](runbook.md#tns-csi-inventory)). `kubernetes_viewers` cannot read the Secrets of `tns-csi` (`kubectl auth can-i`), hence no NAS access. Never `cleanup` nor `adopt` ([questions](#questions)).
- [x] **Docs.** The results of the checks above in [bootstrap](bootstrap.md#8-tns-csi-dashboard-and-metrics), and the alert on failed operations in [observability](../observability/README.md#alerting).

## 4. Validation and recovery

*Tested on 2026-11-30 and 2026-12-01* ([bootstrap](bootstrap.md#7-dynamic-nfs-test)). All the tests use disposable datasets and volumes, never the data of Immich or Nextcloud. The destructive parts are performed by the user, separately from the read-only checks ([AGENTS.md](../../AGENTS.md#commands)). Done: provision, reuse under the same name, the name guard, permissions, quota and expansion, retention, rollback, API interruption, the restarts of the controller, the node plugins and a node. Remains: the NAS restart (a maintenance window: every NFS mount blocks, the static shares too), a chart upgrade (the next Renovate update), then rebuild and Zerobyte (not deployed yet), the conditions to migrate an application. Their commands: [bootstrap](bootstrap.md#9-tns-csi-validation).

### Checks

- [x] **Provision.** A throwaway PVC with `storageClassName: truenas-nfs`, a small requested size, and a non-root pod. Expected: the PVC `Bound`, PV with driver `tns.csi.io` and policy `Retain`, exactly one child dataset `<namespace>_<pvc>` with its comment, `atime` off and the encryption root `workloads`, and one NFS export, actual NFS 4.2 hard mount (not a local directory). The export only allows the nodes subnet. Done on 2026-11-30 ([bootstrap](bootstrap.md#7-dynamic-nfs-test)); the mounts come from the ULA addresses of the nodes, as the export expects.
- [x] **Name guard.** The `ValidatingAdmissionPolicy` loaded without type warning, then two PVCs of `truenas-nfs` refused through a server dry run, which creates nothing ([commands](bootstrap.md#8-tns-csi-dashboard-and-metrics)). Done on 2026-12-01.
- [x] **Permissions and RWX.** The UID/GID of each application (Immich, Nextcloud) can read, create, rename and delete its files, through the `fsGroup` of its pod; a pod using another UID gets the intended access only. Two pods on different nodes see the same test file (same checksum). No SELinux denial on the mounting node (`SELinuxVolumeDenials`, VictoriaLogs), the [read-ahead](../nodes/runbook.md#checking-the-nfs-read-ahead) of the mount. No change to application Pod Security. Done on 2026-12-01: Immich (1000:1000, to confirm at its migration) and Nextcloud (33:33), another UID reads but cannot write. The first pass found `network_fs_t` denials, fixed by the `context` option of the class ([questions](#questions)).
- [x] **Quota and expansion.** Fill a small test dataset to its limit with random data and check the error, increase the PVC request through Git, and check the `refquota` and the usable space from the mounted volume. Existing files still readable; other datasets unaffected. On the NAS, the comment of the export keeps the old size (`CSI Volume: <name> | Capacity: <bytes>`), and so does `tns-csi:capacity_bytes`: the driver only updates the `refquota` ([retention](#checks) and [recovery](#recovery-decisions)). Done on 2026-12-01, in direct I/O: through the page cache, the pod was `OOMKilled` (NFS pages not yet committed count in its memory).
- [x] **Rollback.** A snapshot of the test dataset on the NAS, a change, then a rollback with the pod stopped: the pod sees the old files again. No CSI snapshot ([answer 3](#answers)). Done on 2026-12-01.
- [x] **API interruption.** A temporary Cilium policy that denies the controller the API of the NAS, NFS untouched, as in the [trial](#trial-with-0230). Existing mounts still serve data; a new PVC stays `Pending` with a visible error, then binds once the policy is removed. No duplicate exports or datasets. `TNSCSITrueNASDisconnected` fires after 5 minutes, then resolves. The policy spares the established connection, cut on the NAS: a controller restarted without the API crash-loops without metrics, a case for the default rules ([bootstrap](bootstrap.md#api-interruption)). Done on 2026-12-01.
- [ ] **NAS and node restart.** Restart the NAS in a maintenance window, check that the hard mounts resume (I/O may block during the outage). Restart a node and reschedule a test pod to another node; compare the data. Restart the controller/node plugin and test a chart upgrade using the same disposable PVC. Check for duplicate shares and stale mounts. Done on 2026-12-01: the controller and node plugins restarted, a node rebooted with the pod moved first, no stale mount nor duplicate export. Remains: the NAS restart, in a maintenance window, and the chart upgrade, at the next Renovate update ([bootstrap](bootstrap.md#restarts)).
- [x] **Retention.** The expansion and `Delete` cases, done on 2026-12-01 ([bootstrap](bootstrap.md#retention)); the reuse under the same name passed on 2026-11-30 ([bootstrap](bootstrap.md#7-dynamic-nfs-test)). After an expansion, delete the PVC and its PV, then recreate the PVC with the new size: the driver compares it to the comment of the export, still at the old size, and answers `AlreadyExists` (the PVC `Pending`). Then the workaround: on the NAS, the comment of the export set to the new size in bytes (`midclt call sharing.nfs.update <id> '{"comment": "CSI Volume: <namespace>_<pvc> | Capacity: <bytes>"}'`), and `zfs set tns-csi:capacity_bytes=<bytes>` on the dataset: the PVC binds. To do after every expansion of a real volume, not at the recovery. A PV switched to `Delete` then deleted: the dataset stays (`deleteStrategy: retain`). No cleanup against a live application.
- [ ] **Rebuild.** The [cluster lost](#recovery-decisions) procedure on a throwaway cluster or in a controlled rehearsal: the new PVC gets the existing dataset, an expanded one too once its comment is fixed. The old cluster must not be writing the same volume.
- [ ] **Backups and restore.** Zerobyte on the NAS covers the new datasets under the CSI parent and its exclusions for both applications. Check the source mount of each child dataset, the contents in B2 and an actual restore to new storage, independently of the original dataset and its snapshots. Restore the application files and the corresponding database backup together, in isolation, and start the application against them. With `vault/workloads` locked, a job fails rather than backing up empty folders.

### Trial with 0.23.0

The first trial, on 2026-11-21, with chart 0.23.0, the Full Admin role, and a class without `nameTemplate` nor `deleteStrategy` (datasets `pvc-<uid>`): the checks above are to redo with 0.24.0 and Sharing Admin. Disposable namespace `nfs-trial`; its objects, datasets, exports and snapshots were removed since.

- **Provision.** The PVC `Bound` before any pod, `Retain`, one dataset and one export. On the NAS: encryption root `vault/workloads`, `recordsize` 128K, LZ4, `refquota` 1G.
- **RWX.** Two pods on different nodes read the same file (same checksum), `vers=4.2` and `hard`. Without an `fsGroup`, the root of the dataset was `0:0` `0755` and UID 65534 could not write: the driver does not set the owner. Solved since by the `fsGroup` of the pod ([test](bootstrap.md#7-dynamic-nfs-test)).
- **Quota and expansion.** `dd` of random data stops at the quota with a space error. After the expansion to 2Gi, `refquota` 2G, more space in `df`, the file unchanged.
- **CSI snapshots.** `pool.snapshot.create` refused (`EACCES`) with Sharing Admin, which lacks `SNAPSHOT_WRITE`; the snapshot, the restore and the clone worked with Full Admin. A PVC clone also takes a temporary ZFS snapshot: no workaround. Hence no CSI snapshots ([answer 3](#answers)).
- **API interruption.** A temporary Cilium policy denied the controller the API of the NAS: the mounted I/O kept working, a new PVC stayed `Pending`, then bound once the policy was removed.
- **Restarts.** Controller and node plugin restarted, the pod moved to another node: same checksum. No node reboot nor NAS restart.
- **Same-cluster rebind.** PVC deleted, PV `Released`, its `claimRef` replaced, then a PVC with `volumeName`: same data. Superseded by the reuse under the same name of 0.24.0.
- **Not done:** adoption in another cluster, backup and restore off the NAS.

### Recovery decisions

- The NAS backs up its own datasets, independent of the cluster ([backups](../backups/README.md#nas-data-zerobyte-on-truenas)): Zerobyte and B2. No VolSync on the `truenas-nfs` PVCs ([why](../backups/evaluations.md#rejected-options)). The current VolSync setup uses LINSTOR snapshots and `replicated-temporary` volumes, not the NFS class.
- **Cluster lost, NAS intact.** The datasets are named after their PVCs: once the cluster is rebuilt from Git, a PVC recreated under the same name and size gets its dataset, its files and its export back, with no restore. An expanded volume only if the comment of its export holds the new size ([retention](#checks)). Its database comes back from its CNPG backup: rescan the files newer than the database (Immich, `occ files:scan` for Nextcloud). The Zerobyte volumes do not change.
- **NAS lost, cluster intact.** The PVCs stay bound to datasets that no longer exist: nothing is recreated on its own. Stop the application through Git, rebuild the NAS (pool, encrypted `workloads`, parent dataset, NFS, API key in 1Password, Zerobyte from Git and its [checklist](../backups/bootstrap.md#3-nas-data-zerobyte)). Then delete the PVC and its released PV: Flux recreates the PVC, the driver creates an empty dataset under the same name. Restore it from Zerobyte, then start the application. Restoring before the PVC exists fails: a dataset without the `tns-csi:*` properties is refused. The database, on LINSTOR, is newer than the files: restore it to the time of the backup (CNPG) or rescan the files.
- Check the backup plans when Immich and Nextcloud move: documents and photos are not disposable, even if thumbnails, previews and encoded videos are excluded.
- ZFS snapshots protect against some local mistakes, not the loss of the NAS. A recursive task on the NFS parent, hourly, kept two weeks ([NAS datasets](bootstrap.md#nas-datasets)); they replace the CSI snapshots for rollbacks. A snapshot of the files alone does not make a consistent backup of the database and files. Coordinate the application and CNPG recovery points ([roadmap](../roadmap.md#backups)).
- The fallback to `truenas-csi` changes the CSI driver name and volume handles. A change of StorageClass alone does not migrate an existing volume. Plan a controlled copy/restore or a documented import before using the fallback with real data.

### Done when

- [ ] **Decision.** TNS CSI passes the tests, or the official driver is evaluated with the same checks. No application migration until recovery and the external backup work.
- [ ] **Docs**, in the same commit as the second NFS roadmap item: [storage](README.md) (decisions, status and diagram), [bootstrap](bootstrap.md) (the checks), [runbook](runbook.md) (permissions, lifecycle, adoption and recovery), [evaluations](evaluations.md) (the drivers set aside, the remaining open points), [backups](../backups/README.md) and its procedures (the new datasets), [observability](../observability/README.md), [reference](../reference.md), and the [conventions](../conventions.md#pod-security) where they need to distinguish an existing NAS share from a dynamic PVC. The [roadmap](../roadmap.md#storage) updated and ticked only once done. This plan removed after the last step.
