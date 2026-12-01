# Storage: first deployment

Deploying Piraeus/LINSTOR and checking it. Architecture: [README.md](README.md). On a fresh cluster, the first bootstrap already installs the right schematic and config ([nodes](../nodes/bootstrap.md)) and Flux deploys the storage on its own: only the checks of step 2 are needed.

Create every prerequisite of a step before starting it, then follow the steps in order. The statuses and checkboxes track `kubecluster-01`.

## Prerequisites

| Step | Prerequisite | How | Status |
| --- | --- | --- | --- |
| 1 | The Talos image with the `drbd` extension and the kernel modules `drbd`, `drbd_transport_tcp` and `dm_thin_pool`. | `talos/schematic.yaml`, `talos/patches/drbd.yaml` | Done |
| 1 | The NVMe SSD as an encrypted raw volume `r-storage` on each node. | [nodes](../nodes/bootstrap.md#4-checks-after-the-bootstrap) | Done |
| 2 | Flux running, to apply `kubernetes/apps/piraeus-datastore` and the snapshot-controller. | [cluster/bootstrap.md](../cluster/bootstrap.md#3-bootstrap) | Done |
| 3 | kube-02 joined the cluster (not before: with 2 nodes, losing one also loses the etcd quorum). | [Adding kube-02](../nodes/runbook.md#adding-kube-02) | To do |
| 4 | Disposable NFS export `nas-01-dmz.shelltopia.net:/mnt/vault/kube-test`, nodes authorized, `library/books` writable by the mapped group. | [NFS plan](nfs.md#shares-and-test) | Removed after the test |
| 7 | The parent dataset `vault/workloads/kubernetes/tns.csi.io/nfs` (encrypted by `workloads`), the NFS service, a TrueNAS API user with Sharing Admin and its key in `nas-01-tns-csi`. TNS CSI deployed by Flux (`kubernetes/apps/tns-csi`). | [NFS plan](nfs.md#2-dynamic-nfs-volumes), [datasets](#nas-datasets), [account](#truenas-account-and-api-key) | Done |
| 8 | The Pocket ID client of the dashboard and its item `pocket-id-tns-csi`. | [Below](#8-tns-csi-dashboard-and-metrics) | Done |

## 1. Prepare the nodes

Only for a cluster bootstrapped before the storage was added: the nodes need the `drbd` extension and the kernel modules **before** Flux applies `kubernetes/apps/piraeus-datastore` (otherwise the satellites fail until then).

- [x] **Node by node.** One node at a time, apply the kernel modules, then upgrade to the new schematic (with `siderolabs/drbd`, reboots the node):

  ```sh
  just talos apply-node kube-0X
  just talos upgrade-node kube-0X
  talosctl health                                         # before the next node
  ```

- [x] **Checks on each node:**

  ```sh
  talosctl get extensions
  talosctl read /proc/modules
  talosctl read /sys/module/drbd/parameters/usermode_helper
  ```

  Expected: `drbd` is listed. `drbd`, `drbd_transport_tcp` and `dm_thin_pool` are loaded. `usermode_helper` is `disabled`.

## 2. Deploy and check

- [x] **Deployment.** Push the manifests, then:

  ```sh
  flux get ks -A
  ```

  Expected: `snapshot-controller`, `piraeus-operator` and `piraeus-cluster` are `Ready` (`piraeus-cluster` waits for the two others).

- [x] **Snapshot API:**

  ```sh
  kubectl api-resources --api-group=snapshot.storage.k8s.io
  ```

  Expected: `volumesnapshots`, `volumesnapshotcontents` and `volumesnapshotclasses`.

- [x] **Piraeus:**

  ```sh
  kubectl -n piraeus-datastore get linstorcluster,linstorsatellites,pods -o wide
  ```

  Expected: every condition `True`, one `linstor-satellite`, `linstor-csi-node` and `ha-controller` pod per node, the satellites with the node IPv4 and ULA addresses (host network).

- [x] **LINSTOR nodes** (`kubectl-linstor` plugin, installed by mise):

  ```sh
  kubectl linstor node list
  kubectl linstor node interface list kube-01             # same for each node
  kubectl linstor node list-properties kube-01
  ```

  Expected: every node `Online`. The interfaces are `default-ipv4` and `default-ipv6` (ULA address, never the GUA one), and `PrefNic` is `default-ipv6`.

- [x] **Storage pools:**

  ```sh
  kubectl linstor storage-pool list
  ```

  Expected: one `nvme` pool (`LVM_THIN`, `linstor_nvme/nvme`) per node, with about 1 TB of capacity, plus the `DfltDisklessStorPool`.

- [x] **Classes:**

  ```sh
  kubectl get storageclass,volumesnapshotclass
  ```

  Expected: `replicated (default)`, `local` and `linstor`.

- [x] **A volume of each class, a snapshot and a restore**, in the [`debug` namespace](../cluster/README.md#pod-security) (busybox runs as root):

  ```sh
  kubectl -n debug apply -f - <<'EOF'
  apiVersion: v1
  kind: PersistentVolumeClaim
  metadata:
    name: pvctest-replicated
  spec:
    accessModes: [ReadWriteOnce]
    resources:
      requests:
        storage: 1Gi
  ---
  apiVersion: v1
  kind: PersistentVolumeClaim
  metadata:
    name: pvctest-local
  spec:
    storageClassName: local
    accessModes: [ReadWriteOnce]
    resources:
      requests:
        storage: 1Gi
  ---
  apiVersion: v1
  kind: Pod
  metadata:
    name: pvctest
  spec:
    containers:
      - name: pvctest
        image: docker.io/library/busybox
        command: [sh, -c, 'echo hello > /replicated/test && echo hello > /local/test && sleep infinity']
        volumeMounts:
          - name: replicated
            mountPath: /replicated
          - name: local
            mountPath: /local
    volumes:
      - name: replicated
        persistentVolumeClaim:
          claimName: pvctest-replicated
      - name: local
        persistentVolumeClaim:
          claimName: pvctest-local
  EOF
  kubectl -n debug wait --for=condition=Ready pod/pvctest
  kubectl linstor resource list
  # replicated volume: UpToDate on 2 nodes (the node of the pod and another one); with 3 nodes,
  # a third TieBreaker (diskless) resource. local volume: a single resource without DRBD.
  kubectl -n debug apply -f - <<'EOF'
  apiVersion: snapshot.storage.k8s.io/v1
  kind: VolumeSnapshot
  metadata:
    name: pvctest
  spec:
    source:
      persistentVolumeClaimName: pvctest-replicated
  ---
  apiVersion: v1
  kind: PersistentVolumeClaim
  metadata:
    name: pvctest-restore
  spec:
    dataSource:
      apiGroup: snapshot.storage.k8s.io
      kind: VolumeSnapshot
      name: pvctest
    accessModes: [ReadWriteOnce]
    resources:
      requests:
        storage: 1Gi
  ---
  apiVersion: v1
  kind: Pod
  metadata:
    name: pvctest-restore
  spec:
    restartPolicy: Never
    containers:
      - name: pvctest
        image: docker.io/library/busybox
        command: [cat, /restore/test]
        volumeMounts:
          - name: restore
            mountPath: /restore
    volumes:
      - name: restore
        persistentVolumeClaim:
          claimName: pvctest-restore
  EOF
  kubectl -n debug wait --for=jsonpath='{.status.readyToUse}'=true volumesnapshot/pvctest --timeout=5m
  # The restore PVC fails ("snapshot pvctest not bound") until the snapshot is ready, then the
  # provisioner retries with a growing delay (up to 5 minutes).
  kubectl -n debug wait --for=jsonpath='{.status.phase}'=Succeeded pod/pvctest-restore --timeout=10m
  kubectl -n debug logs pvctest-restore          # hello
  ```

  Expected: the restore pod prints `hello`.

  Clean up. The classes use `reclaimPolicy: Retain`: the PVs stay `Released`, delete them, then their LINSTOR resources ([orphan volumes](runbook.md#orphan-volumes)):

  ```sh
  kubectl -n debug delete pod pvctest pvctest-restore
  kubectl -n debug delete volumesnapshot pvctest
  kubectl -n debug delete pvc pvctest-replicated pvctest-local pvctest-restore
  kubectl delete pv <name>
  kubectl linstor resource-definition delete <pv name>
  ```

## 3. Failover test

- [ ] **Failover.** Once kube-02 has joined, run a pod using a `replicated` volume and power off its node. Then, while the node is away:

  ```sh
  kubectl linstor resource list
  ```

  Expected: the HA controller deletes the pod once the node has lost quorum on the volume, and it restarts on another node with its data, without intervention. The replica of the lost node is `Unknown`/`Outdated`; when the node comes back, DRBD only resynchronizes the blocks written in the meantime.

## 4. Static NFS test

*Partially tested on 2026-11-18.* Independent of the LINSTOR failover test. These ephemeral resources are applied and removed by hand, not by Flux. They only use the disposable `kube-test` export, never the existing media or groupware shares. The `debug` namespace is privileged; the pod itself follows the `restricted` security settings, but this does not test admission in a `restricted` namespace. The test uses UID/GID `65534:65534`, while the NAS maps the group to `dataset-media` (`4002`).

- [x] **Create the test resources.** First make sure there is no existing PV `debug-nfs-test`, PVC `nfs-test` or pod `nfs-test` in `debug`: do not overwrite another test. The PV capacity is required by Kubernetes, not a quota on the NAS.

  ```sh
  kubectl get pv debug-nfs-test
  kubectl -n debug get pvc nfs-test
  kubectl -n debug get pod nfs-test
  ```

  Expected: each command reports `NotFound`. If any resource exists, stop and investigate before continuing.

  ```sh
  kubectl apply -f - <<'EOF'
  apiVersion: v1
  kind: PersistentVolume
  metadata:
    name: debug-nfs-test
  spec:
    capacity:
      storage: 1Gi
    accessModes: [ReadWriteMany]
    persistentVolumeReclaimPolicy: Retain
    storageClassName: ""
    mountOptions: [nfsvers=4.2]
    nfs:
      server: nas-01-dmz.shelltopia.net
      path: /mnt/vault/kube-test
    claimRef:
      namespace: debug
      name: nfs-test
  ---
  apiVersion: v1
  kind: PersistentVolumeClaim
  metadata:
    name: nfs-test
    namespace: debug
  spec:
    accessModes: [ReadWriteMany]
    storageClassName: ""
    volumeName: debug-nfs-test
    resources:
      requests:
        storage: 1Gi
  ---
  apiVersion: v1
  kind: Pod
  metadata:
    name: nfs-test
    namespace: debug
  spec:
    automountServiceAccountToken: false
    securityContext:
      runAsNonRoot: true
      runAsUser: 65534
      runAsGroup: 65534
      seccompProfile:
        type: RuntimeDefault
    containers:
      - name: test
        image: docker.io/library/busybox
        command: [sh, -c, 'sleep 86400']
        securityContext:
          allowPrivilegeEscalation: false
          readOnlyRootFilesystem: true
          capabilities:
            drop: [ALL]
        resources:
          requests:
            cpu: 10m
            memory: 16Mi
          limits:
            memory: 32Mi
        volumeMounts:
          - name: share
            mountPath: /mnt/rw
          - name: share
            mountPath: /mnt/ro
            readOnly: true
    volumes:
      - name: share
        persistentVolumeClaim:
          claimName: nfs-test
  EOF
  kubectl -n debug wait --for=condition=Ready pod/nfs-test --timeout=5m
  kubectl -n debug get pvc nfs-test
  kubectl -n debug get pod nfs-test -o wide
  ```

  Expected: the pod is `Ready` and the PVC is `Bound` to `debug-nfs-test`. Note the pod's node for the node-side checks. If the pod is not ready, inspect `kubectl -n debug describe pod nfs-test` and the NAS export and network before continuing.

- [x] **Permissions and read/write.** Check the pod identity and directory permissions, then create a test file without overwriting an existing one:

  ```sh
  kubectl -n debug exec nfs-test -- id
  kubectl -n debug exec nfs-test -- ls -ldn /mnt/rw /mnt/rw/library /mnt/rw/library/books
  kubectl -n debug exec nfs-test -- sh -c 'set -C; echo nfs-test > /mnt/rw/library/books/kubernetes-nfs-test.txt'
  kubectl -n debug exec nfs-test -- ls -ln /mnt/rw/library/books/kubernetes-nfs-test.txt
  kubectl -n debug exec nfs-test -- cat /mnt/rw/library/books/kubernetes-nfs-test.txt
  ```

  Expected: the pod runs as `65534:65534`; the file is created and contains `nfs-test`. The server checks the mapped `nfsnobody:dataset-media` identity, not the pod's primary GID. Check the file owner and group on the NAS too. If the file already exists, the create fails: inspect it rather than overwriting it.

  Observed on kube-03: the pod ran as `65534:65534`, created and read the file; its ownership in the pod was `65534:4002`. The separate NAS-side ownership check moves to the first media application, on the `media` share: `kube-test` is removed.

- [x] **Read-only mount.** Read the same file through the second mount and attempt a write:

  ```sh
  kubectl -n debug exec nfs-test -- cat /mnt/ro/library/books/kubernetes-nfs-test.txt
  kubectl -n debug exec nfs-test -- sh -c 'if echo unexpected >> /mnt/ro/library/books/kubernetes-nfs-test.txt; then echo "ERROR: read-only mount allowed a write"; exit 1; else echo "Write refused as expected"; fi'
  kubectl -n debug exec nfs-test -- cat /mnt/rw/library/books/kubernetes-nfs-test.txt
  ```

  Expected: the read succeeds, the write fails with a read-only filesystem error, and the file still contains only `nfs-test`. Stop if the write succeeds or fails for another reason. Observed on kube-03: all three checks passed.

- [x] **Mount and read-ahead.** Inspect the mount on the node hosting the pod, then follow [checking the NFS read-ahead](../nodes/runbook.md#checking-the-nfs-read-ahead) on that same node:

  ```sh
  talosctl -n <node> read /proc/mounts | grep kube-test
  ```

  Expected: NFS 4.2 (`vers=4.2`) to the test export. Check the actual IPv6 source and return path on the NAS, and the read-ahead as described in the linked procedure. Observed on kube-03: NFS 4.2, a hard mount, `proto=tcp6` and read-ahead `16000` KiB, the expected embedded default. The return path, confirmed on 2026-11-30: the NAS answers the nodes through its interface on the nodes subnet ([network](../network/README.md#nas-no-asymmetric-path)).

- [x] **Clean up.** Remove only the test file, pod, PVC and PV. `Retain` and the static NFS PV do not delete the NAS dataset or export. The resources were recreated for the read-ahead check and need to be removed again; only remove the test file if it was recreated.

  ```sh
  kubectl -n debug exec nfs-test -- rm /mnt/rw/library/books/kubernetes-nfs-test.txt
  kubectl -n debug delete pod nfs-test
  kubectl -n debug delete pvc nfs-test
  kubectl delete pv debug-nfs-test
  ```

  Expected: the Kubernetes resources are gone and the dataset and export still exist on the NAS. Confirm the test file is gone and the rest of the dataset is intact before deciding whether to remove the disposable dataset separately. Done: the dataset and its export were then removed from the NAS (2026-11-30).

  Delete the PVC before the PV: Kubernetes protects a PV that is still bound to a claim. If `kubectl delete pv` waits after the pod is gone, delete the PVC in another terminal, then check both resources. If it still waits, inspect the PV and PVC with `kubectl describe` before taking further action; do not remove protection finalizers to force deletion.

## 5. Static NFS claims

*Binding checked; access and permissions with the first applications.* The manifests create the namespace `media` and the two PV/PVC pairs, independently of the application migrations. A bound claim does not prove that the NAS export is reachable: the mount happens when a pod uses it.

- [x] **Flux and binding.** After Flux applies the manifests:

  ```sh
  flux get kustomizations -A
  kubectl get pv nfs-media-media nfs-backups-groupware
  kubectl -n media get pvc media
  kubectl -n backups get pvc groupware
  ```

  Expected: `media-nfs` and `backups-nfs` are `Ready`; both PVCs are `Bound` to their respective PVs. Test actual access and permissions when the applications are migrated.

## 6. LINSTOR GUI

The Flux Kustomization `linstor-gui` exposes `https://linstor.shelltopia.org/ui/` on the `internal` Gateway. The same `SecurityPolicy` protects `/ui`, `/v1` and the OIDC callback and logout paths. `/api` (LINSTOR Gateway, not deployed) and `/metrics` are not routed. Controller Auth and LINSTOR tokens remain disabled for existing clients ([decisions](README.md#decisions)).

Before rolling out, follow the [ingress procedure](../ingress/runbook.md#a-ui-without-a-login-of-its-own):

- [x] **Pocket ID.** Create a confidential Pocket ID client with PKCE, restricted to `kubernetes_admins`. Use `https://linstor.shelltopia.org/oauth2/callback` as the redirect URI and `https://linstor.shelltopia.org/` as the logout callback.
- [x] **1Password.** Create `pocket-id-linstor-gui` in the `kubernetes` vault: `username` is the client ID, `credential` the client secret.

- [x] **Root redirect.** `curl -sI https://linstor.shelltopia.org/` should return `302` with a `Location` pointing to `/ui/`. The destination still requires OIDC.
- [x] **Paths.** In a signed-in browser, check that all GUI requests succeed through `/ui/` and `/v1`. From a fresh session, both `/ui/` and `/v1/nodes` must redirect to Pocket ID, not return controller data. `/metrics` must not be routed.
- [x] **Access.** Check the policy is accepted, an administrator can sign in and view nodes, pools and volumes, and an unauthenticated or unauthorized user cannot access the GUI or its API. Test without making storage changes.
- [x] **Bypasses.** Check the route is attached only to the `internal` Gateway, review network policies and Kubernetes access to the controller Service and port-forward, and verify that the intended external access cannot bypass OIDC. OIDC does not protect direct cluster access to the API.
- [ ] **Direct access and metrics.** After reconciliation, Hubble shows the direct connections of the `external` Gateway proxy to the controller on TCP 3370 dropped. `VMAgent` still scrapes `/metrics` on that port, the GUI works through `internal` with OIDC, and the CSI clients reach the controller. `VMAgent` keeps a direct access to the GUI and the API: they share the port with the metrics.

## 7. Dynamic NFS test

The NAS side of the prerequisite 7, then the first checks of TNS CSI.

### NAS datasets

The parent datasets, done for the 0.23.0 trial and still in place:

- `vault/workloads`, an encryption root with a passphrase (the pool root stays unencrypted), never exported. Unlocked by hand after a restart of the NAS, before checking the mounts or the backups.
- `kubernetes`, `tns.csi.io` and `nfs` beneath it, encryption inherited. On `nfs`: the Generic preset, `recordsize` 128K and LZ4 inherited, not shared itself.
- A recursive periodic snapshot task on `nfs`: hourly, kept two weeks. It covers the new child datasets.

### TrueNAS account and API key

The API identity of the driver, not the owner of the files nor the UID of a pod. Done for the 0.23.0 trial.

1. In **Credentials → Local Groups**, check that GID `2002` is free and create `tns-csi` with that GID. Assign it the built-in **Sharing Administrator** privilege (`SHARING_ADMIN`), never Full Administrator nor sudo. The role covers the datasets, the exports and the ACLs of the whole NAS, not only the CSI subtree ([TrueNAS RBAC](https://api.truenas.com/v25.10/rbac.html#sharing-admin)).
2. In **Credentials → Local Users**, check that UID `2002` is free and create `tns-csi` with that UID and the primary group `tns-csi`, no other privileged group. No password login, SSH, SMB nor sudo; a non-login shell.
3. From the administrator session, **API Keys** (account menu, top right): add `kubecluster-01-tns-csi` for the user `tns-csi`. The key has the privileges of the account, no dataset scope. No expiration: rotated by hand, a new key in the item before revoking the old one.
4. Store the key directly in `nas-01-tns-csi` (`kubernetes` vault, `username`: `tns-csi`, `credential`: the key), never in Git, a command line or a ticket. The `ExternalSecret` adds the `wss://` URL; the TLS certificate of the NAS must hold `nas-01-dmz.shelltopia.net` in its SANs.

An API call denied: find the exact method and its role before changing anything. No Full Admin for the CSI snapshots or clones ([decision](nfs.md#answers)).

### Checks

*Tested on 2026-11-30, chart 0.24.0.* The first checks of TNS CSI ([NFS plan](nfs.md#checks)): a throwaway PVC `tns-test` of the `truenas-nfs` class in `debug`, so a dataset `debug_tns-test`, mounted by a pod with the `restricted` security settings and an `fsGroup`. The resources are applied and removed by hand, not by Flux. The commands on the NAS run in its shell (`sudo` if needed).

- [x] **Nothing to overwrite.** No PVC or pod `tns-test` in `debug`, and no dataset `vault/workloads/kubernetes/tns.csi.io/nfs/debug_tns-test` on the NAS: the driver would reuse it.

  ```sh
  kubectl -n debug get pvc tns-test
  kubectl -n debug get pod tns-test
  ```

  Expected: `NotFound` for both.

- [x] **Provision and mount.** The pod sets an `fsGroup`, to check the change of owner by the kubelet (`fsGroupPolicy: File`), with `OnRootMismatch` as for the large volumes ([StorageClass](nfs.md#storageclass)):

  ```sh
  kubectl apply -f - <<'EOF'
  apiVersion: v1
  kind: PersistentVolumeClaim
  metadata:
    name: tns-test
    namespace: debug
  spec:
    accessModes: [ReadWriteMany]
    storageClassName: truenas-nfs
    resources:
      requests:
        storage: 1Gi
  ---
  apiVersion: v1
  kind: Pod
  metadata:
    name: tns-test
    namespace: debug
  spec:
    automountServiceAccountToken: false
    securityContext:
      runAsNonRoot: true
      runAsUser: 65534
      runAsGroup: 65534
      fsGroup: 65534
      fsGroupChangePolicy: OnRootMismatch
      seccompProfile:
        type: RuntimeDefault
    containers:
      - name: test
        image: docker.io/library/busybox
        command: [sh, -c, 'sleep 86400']
        securityContext:
          allowPrivilegeEscalation: false
          readOnlyRootFilesystem: true
          capabilities:
            drop: [ALL]
        resources:
          requests:
            cpu: 10m
            memory: 16Mi
          limits:
            memory: 32Mi
        volumeMounts:
          - name: data
            mountPath: /data
    volumes:
      - name: data
        persistentVolumeClaim:
          claimName: tns-test
  EOF
  kubectl -n debug wait --for=jsonpath='{.status.phase}'=Bound pvc/tns-test --timeout=2m
  kubectl -n debug wait --for=condition=Ready pod/tns-test --timeout=5m
  kubectl get pv -o custom-columns=NAME:.metadata.name,CLAIM:.spec.claimRef.name,POLICY:.spec.persistentVolumeReclaimPolicy,DRIVER:.spec.csi.driver | grep tns-test
  kubectl get pv <pv> -o yaml
  ```

  Expected: the PVC `Bound`, the pod `Ready`. The PV has the driver `tns.csi.io`, the policy `Retain`, and in its `volumeAttributes` the server `nas-01-dmz.shelltopia.net` and the export `/mnt/vault/workloads/kubernetes/tns.csi.io/nfs/debug_tns-test`. If not, `kubectl -n debug describe` the PVC and the pod, and read the logs below.

- [x] **In the pod.** Identity, owner, quota and mount, then a test file without overwriting an existing one:

  ```sh
  kubectl -n debug exec tns-test -- id
  kubectl -n debug exec tns-test -- ls -ldn /data
  kubectl -n debug exec tns-test -- sh -c 'set -C; echo tns-test > /data/tns-test.txt'
  kubectl -n debug exec tns-test -- ls -ln /data/tns-test.txt
  kubectl -n debug exec tns-test -- df -h /data
  kubectl -n debug exec tns-test -- grep debug_tns-test /proc/mounts
  ```

  Expected: `uid=65534 gid=65534`, 65534 in the groups. `/data` owned by the group `65534` with the setgid bit: the kubelet changed it, through the `maproot` `root` of the export. The file owned by `65534:65534`. About 1 GB in `df` (the `refquota`). An `nfs4` mount with `vers=4.2` and `hard`.

- [x] **Driver logs.** With a label selector, `kubectl logs` keeps only the last 10 lines without `--tail=-1`:

  ```sh
  kubectl -n tns-csi logs deploy/tns-csi-controller -c tns-csi-plugin | grep -i debug_tns-test
  kubectl -n tns-csi logs -l app.kubernetes.io/name=tns-csi-driver,app.kubernetes.io/component=node -c tns-csi-plugin --prefix --tail=-1 | grep -i 'hostPID\|debug_tns-test\|error'
  ```

  Expected: the controller creates `debug_tns-test`. Every node plugin logs `Host processes are not visible (no hostPID)` at startup (the patch of the HelmRelease), and the one of the pod's node mounts the volume without error.

- [x] **On the NAS.** Properties, comment and export of the dataset:

  ```sh
  zfs get -o property,value,source atime,recordsize,compression,encryptionroot,refquota,tns-csi:managed_by,tns-csi:csi_volume_name,tns-csi:pvc_namespace,tns-csi:pvc_name,tns-csi:cluster_id,tns-csi:delete_strategy vault/workloads/kubernetes/tns.csi.io/nfs/debug_tns-test
  midclt call pool.dataset.query '[["id","=","vault/workloads/kubernetes/tns.csi.io/nfs/debug_tns-test"]]' | jq '.[0].comments.value'
  midclt call sharing.nfs.query '[["path","=","/mnt/vault/workloads/kubernetes/tns.csi.io/nfs/debug_tns-test"]]' | jq '.[0] | {path, enabled, networks, hosts, maproot_user, maproot_group, comment}'
  ls -ln /mnt/vault/workloads/kubernetes/tns.csi.io/nfs/debug_tns-test
  ```

  Expected: `atime` `off` (local), `recordsize` `128K` and the compression inherited, `encryptionroot` `vault/workloads`, `refquota` `1G`. `tns-csi:delete_strategy` `retain`, `tns-csi:cluster_id` `kubecluster-01`, `tns-csi:pvc_namespace`/`pvc_name` `debug`/`tns-test`. The comment `debug/tns-test`. The export with `networks` `fd38:4c4d:8f66:f::/64` only, no `hosts`, `maproot` `root`/`wheel`. The file owned by `65534:65534` on the NAS too. The mounts come from the ULA addresses of the nodes, in `fd38:4c4d:8f66:f::/64` (`ss -tn '( sport = :2049 )'` on the NAS), as the export expects: observed on 2026-11-30.

- [x] **Same dataset under the same name.** Remove the claim and its PV, then recreate the claim with the same name and size:

  ```sh
  kubectl -n debug delete pod tns-test
  kubectl -n debug delete pvc tns-test
  kubectl get pv <pv>
  kubectl delete pv <pv>
  ```

  Expected: the PV `Released`, then deleted; the dataset and its export stay on the NAS (`Retain`, `deleteStrategy: retain`). Apply the manifests of the provision step again, then:

  ```sh
  kubectl -n debug exec tns-test -- cat /data/tns-test.txt
  ```

  Expected: a new PV (another `pvc-…` name) on the same dataset `debug_tns-test`; the file still holds `tns-test`; the controller logs an existing volume, not a creation. The other cases of the [retention check](nfs.md#checks) (after an expansion, a PV switched to `Delete`) remain to test.

- [x] **Clean up.** The claim and its PV, then the export and the dataset by hand on the NAS (*Shares › NFS*, then *Datasets*): the driver never deletes a dataset (`deleteStrategy: retain`, and Sharing Admin cannot).

  ```sh
  kubectl -n debug delete pod tns-test
  kubectl -n debug delete pvc tns-test
  kubectl delete pv <pv>
  ```

  Delete the PVC before the PV, as in the [static test](#4-static-nfs-test).

## 8. TNS CSI dashboard and metrics

The Flux Kustomization `tns-csi-dashboard` exposes `https://tns-csi.shelltopia.org/dashboard/` on the `internal` Gateway, behind an OIDC `SecurityPolicy` ([decision](nfs.md#3-monitoring-and-administration)).

- [x] **Pocket ID.** A confidential client with PKCE, restricted to `kubernetes_admins`, redirect URI `https://tns-csi.shelltopia.org/oauth2/callback`, logout callback `https://tns-csi.shelltopia.org/` (`logoutPath: /logout` of the policy). Its id and secret in `pocket-id-tns-csi` (`kubernetes` vault: `username` and `credential`).
- [x] **Access.** `/` redirects to `/dashboard/`; `/dashboard/` and `/dashboard/api/volumes` require the login. An administrator sees the inventory, a viewer is refused, `/metrics` is not routed.
- [ ] **Direct paths.** Hubble shows the direct connections of `VMAgent` and of the `external` Gateway proxy to the controller on TCP 2137 dropped, and the scrape on TCP 8080 forwarded. From the node of the controller (`kubectl get pod -n tns-csi -l app.kubernetes.io/component=controller -o wide`), a `hostNetwork` pod gets no answer on 2137, while the controller stays `Ready` (its probes use `healthz`):

  ```sh
  kubectl -n tns-csi get pod -l app.kubernetes.io/component=controller -o jsonpath='{.items[0].status.podIP}'
  kubectl debug node/<node> -n debug -it --image=docker.io/library/busybox -- wget -T 5 -O- http://<pod-ip>:2137/dashboard/
  ```

  Expected: a timeout, and a `Policy denied` drop in `hubble observe -P --verdict DROPPED --to-pod tns-csi/<controller-pod> --last 20`. Delete the debug pod afterwards.

- [ ] **Name guard.** The policy is loaded, and refuses the names that the driver would truncate or collapse. A server dry run goes through the admission and creates nothing:

  ```sh
  kubectl get validatingadmissionpolicy truenas-nfs-pvc-name -o jsonpath='{.status}'
  for name in a--b a-really-long-claim-name-that-goes-well-over-the-limit-of-the-dataset; do
    kubectl -n debug create --dry-run=server -f - <<EOF
  apiVersion: v1
  kind: PersistentVolumeClaim
  metadata:
    name: $name
  spec:
    accessModes: [ReadWriteMany]
    storageClassName: truenas-nfs
    resources:
      requests:
        storage: 1Gi
  EOF
  done
  ```

  Expected: no `typeChecking` warning in the status; both PVCs refused with the message of the policy (`--`, then over 63 characters). The same PVC named `tns-test` passes (`created (server dry run)`).

- [ ] **Metrics.** The controller target `UP` in `VMAgent` (TCP 8080) and `TNSCSITrueNASDisconnected` loaded in `VMAlert`: done on 2026-12-01. In Grafana, **TNS CSI Overview** shows the connection, the NFS operations and the capacity of the `truenas-nfs` PVCs (kube-state-metrics: `tns_csi_volume_capacity_bytes` is lost at each restart of the controller).
