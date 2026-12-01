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

  Expected: a new PV (another `pvc-…` name) on the same dataset `debug_tns-test`; the file still holds `tns-test`; the controller logs an existing volume, not a creation. The other cases (after an expansion, a PV switched to `Delete`): [retention](#retention).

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
- [x] **Direct paths.** *Done on 2026-12-01, from a node: timeout, `Policy denied` drop on 2137, the controller `Ready`, the scrape on 8080 forwarded. `VMAgent` and the `external` proxy are not tested from their pods: an ephemeral container would stay in their spec; the same deny rule covers them.* Hubble shows the direct connections of `VMAgent` and of the `external` Gateway proxy to the controller on TCP 2137 dropped, and the scrape on TCP 8080 forwarded. From the node of the controller (`kubectl get pod -n tns-csi -l app.kubernetes.io/component=controller -o wide`), a `hostNetwork` pod gets no answer on 2137, while the controller stays `Ready` (its probes use `healthz`):

  ```sh
  kubectl -n tns-csi get pod -l app.kubernetes.io/component=controller -o jsonpath='{.items[0].status.podIP}'
  kubectl debug node/<node> -n debug -it --image=docker.io/library/busybox -- wget -T 5 -O- http://<pod-ip>:2137/dashboard/
  ```

  Expected: a timeout, and a `Policy denied` drop in `hubble observe -P --verdict DROPPED --to-pod tns-csi/<controller-pod> --last 20`. Delete the debug pod afterwards.

- [x] **Name guard.** *Done on 2026-12-01: no warning, both names refused, `tns-test` accepted.* The policy is loaded, and refuses the names that the driver would truncate or collapse. A server dry run goes through the admission and creates nothing:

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

- [x] **Metrics.** *Done on 2026-12-01, every panel with data during the [validation](#9-tns-csi-validation).* The controller target `UP` in `VMAgent` (TCP 8080) and `TNSCSITrueNASDisconnected` loaded in `VMAlert`. In Grafana, **TNS CSI Overview** shows the connection, the NFS operations and the capacity of the `truenas-nfs` PVCs (kube-state-metrics: `tns_csi_volume_capacity_bytes` is lost at each restart of the controller).

- [ ] **Failed operations.** `TNSCSIVolumeOperationErrors`, added after the [retention](#retention) checks. Its expression against `VMSingle` (port-forward of the [setup](#setup)), then a refused creation: a claim deleted with its PV, recreated with another size, so the comment of the export no longer matches.

  ```sh
  curl -s localhost:8428/api/v1/query --data-urlencode 'query=sum by (namespace, operation) (increase_pure(tns_csi_volume_operations_total{namespace="tns-csi",status="error"}[15m]))' | jq -c '.data.result[] | [.metric.operation, .value[1]]'
  tns_pvc tns-test 1Gi
  kubectl -n debug wait --for=jsonpath='{.status.phase}'=Bound pvc/tns-test --timeout=2m
  PV=$(kubectl -n debug get pvc tns-test -o jsonpath='{.spec.volumeName}')
  kubectl -n debug delete pvc tns-test
  kubectl delete pv "$PV"
  tns_pvc tns-test 2Gi
  curl -s localhost:8080/api/v1/alerts | jq -c '.data.alerts[] | select(.name == "TNSCSIVolumeOperationErrors") | [.state, .labels.operation]'
  ```

  Expected: the rule loaded in `VMAlert`; the claim `Pending` with `AlreadyExists`, the alert `firing` within a few minutes (`warning`: it notifies). Then the claim deleted (no PV), the alert resolved after 15 minutes, and the export and dataset removed on the NAS ([clean up](#clean-up)).

## 9. TNS CSI validation

The remaining [checks](nfs.md#checks) of TNS CSI, in their order, before migrating an application. Throwaway claims in `debug` only, applied and removed by hand, not by Flux. The `kubectl` commands that change the cluster, `talosctl` and the commands on the NAS are run by the user. The NAS commands run in its shell (`sudo` if needed), with:

```sh
D=vault/workloads/kubernetes/tns.csi.io/nfs
```

### Setup

- [x] **Helpers.** In the shell of the workstation (bash or zsh). A claim of the class, and a pod with the `restricted` settings, spread over the nodes, with an optional `fsGroup` and claim (`tns-test` by default):

  ```sh
  tns_pvc() {  # tns_pvc <name> <size>
    kubectl apply -f - <<EOF
  apiVersion: v1
  kind: PersistentVolumeClaim
  metadata:
    name: $1
    namespace: debug
  spec:
    accessModes: [ReadWriteMany]
    storageClassName: truenas-nfs
    resources:
      requests:
        storage: $2
  EOF
  }

  tns_pod() {  # tns_pod <name> <uid>:<gid> [<fsGroup>] [<claim>]
    kubectl apply -f - <<EOF
  apiVersion: v1
  kind: Pod
  metadata:
    name: $1
    namespace: debug
    labels:
      app.kubernetes.io/name: tns-test
  spec:
    automountServiceAccountToken: false
    terminationGracePeriodSeconds: 0
    affinity:
      podAntiAffinity:
        preferredDuringSchedulingIgnoredDuringExecution:
          - weight: 100
            podAffinityTerm:
              topologyKey: kubernetes.io/hostname
              labelSelector:
                matchLabels:
                  app.kubernetes.io/name: tns-test
    securityContext:
      runAsNonRoot: true
      runAsUser: ${2%:*}
      runAsGroup: ${2#*:}${3:+
      fsGroup: $3
      fsGroupChangePolicy: OnRootMismatch}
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
          claimName: ${4:-tns-test}
  EOF
    kubectl -n debug wait --for=condition=Ready "pod/$1" --timeout=5m
  }
  ```

  The APIs of `VMSingle` and `VMAlert`, in two other terminals, for the metrics and the alerts below:

  ```sh
  kubectl -n observability port-forward svc/vmsingle-victoria-metrics-k8s-stack 8428
  kubectl -n observability port-forward svc/vmalert-victoria-metrics-k8s-stack 8080
  ```

- [x] **Nothing left.** No test claim nor pod in `debug`, and on the NAS no test dataset under the parent:

  ```sh
  kubectl -n debug get pvc,pod
  kubectl get pv | grep debug/
  ```

  ```sh
  zfs list -r -o name,refquota "$D"
  ```

  Expected: no `tns-*` claim, pod nor PV; no `debug_*` dataset. A leftover `debug_tns-test` is reused by the driver under the same name and size: remove its export and dataset by hand first. Then the claim:

  ```sh
  tns_pvc tns-test 1Gi
  kubectl -n debug wait --for=jsonpath='{.status.phase}'=Bound pvc/tns-test --timeout=2m
  ```

### Permissions and RWX

The UID of each application: Nextcloud `www-data` (33:33, Debian image `fpm`); Immich runs as root by default, a non-root UID to choose for `restricted` (1000:1000 below, to confirm at its migration).

- [x] **Immich identity.** A pod with UID, GID and `fsGroup` 1000; create, rename and delete, then a file for the RWX check:

  ```sh
  tns_pod tns-a 1000:1000 1000
  kubectl -n debug exec tns-a -- sh -c 'id; ls -ldn /data'
  kubectl -n debug exec tns-a -- sh -c 'set -e -C; cd /data; echo immich > a.txt; mv a.txt b.txt; mkdir d; echo x > d/f; rm -r d; head -c 10485760 /dev/urandom > rwx.bin; sha256sum rwx.bin; ls -ln'
  ```

  Expected: `uid=1000 gid=1000`; `/data` owned by the group 1000 with the setgid bit; every command succeeds; the files owned by `1000:1000`.

- [x] **RWX across nodes.** A second pod with the same identity, on the other node:

  ```sh
  tns_pod tns-b 1000:1000 1000
  kubectl -n debug get pod -l app.kubernetes.io/name=tns-test -o wide
  kubectl -n debug exec tns-b -- sha256sum /data/rwx.bin
  kubectl -n debug exec tns-b -- sh -c 'set -C; echo from-b > /data/from-b.txt'
  kubectl -n debug exec tns-a -- cat /data/from-b.txt
  ```

  Expected: `tns-a` and `tns-b` on different nodes; the same checksum as in `tns-a`; `from-b` read from `tns-a`.

- [x] **Another UID.** A pod without the group of the volume:

  ```sh
  tns_pod tns-c 2000:2000
  kubectl -n debug exec tns-c -- sh -c 'id; cat /data/b.txt; touch /data/c.txt'
  ```

  Expected: `Permission denied` on the write (`/data` is `2775`, not writable by others). The read follows the mode of the file (`0644` with the default umask): readable. Only a pod of the same namespace can mount the claim. Then:

  ```sh
  kubectl -n debug delete pod tns-a tns-b tns-c
  ```

- [x] **Nextcloud identity.** The same volume with the `fsGroup` 33: the kubelet changes the owner of every file (the root no longer matches):

  ```sh
  tns_pod tns-a 33:33 33
  kubectl -n debug exec tns-a -- sh -c 'id; ls -lnR /data'
  kubectl -n debug exec tns-a -- sh -c 'set -e -C; cd /data; echo nextcloud > n.txt; mv n.txt m.txt; rm m.txt; sha256sum rwx.bin'
  ```

  Expected: `uid=33 gid=33`; every file and directory in the group 33, `/data` with the setgid bit; the commands succeed; the checksum unchanged.

- [x] **Node side.** SELinux, mount options and read-ahead on the node of `tns-a`:

  ```sh
  NODE=$(kubectl -n debug get pod tns-a -o jsonpath='{.spec.nodeName}')
  talosctl -n "$NODE" read /proc/self/mountinfo | grep debug_tns-test
  talosctl -n "$NODE" read /sys/class/bdi/0:NN/read_ahead_kb
  ```

  `0:NN` is the device number of the `mountinfo` line ([read-ahead](../nodes/runbook.md#checking-the-nfs-read-ahead)). Expected: two `nfs4` lines, the staging `globalmount` of the driver and its bind mount into the pod, with `vers=4.2`, `hard`, `nosharecache` and `context="system_u:object_r:ephemeral_t:s0"`, from the ULA address of the node; `16000` (or `16384`).

  First pass on 2026-12-01: no `context`, `pod_t` denied `write` on `network_fs_t` (the Talos label of the NFS mounts, which no pod may read or write). Fixed by the `context` option of the class. The PV of `tns-test` was created before it: patch it, then mount it again ([SELinux label](runbook.md#selinux-label-of-an-existing-volume)):

  ```sh
  PV=$(kubectl -n debug get pvc tns-test -o jsonpath='{.spec.volumeName}')
  kubectl get sc truenas-nfs -o jsonpath='{.mountOptions}{"\n"}'
  kubectl patch pv "$PV" --type merge -p '{"spec":{"mountOptions":["vers=4.2","hard","context=system_u:object_r:ephemeral_t:s0"]}}'
  kubectl -n debug delete pod -l app.kubernetes.io/name=tns-test
  ```

  Expected: the class lists the `context` option (Flux applied it). Then `tns_pod` again for `tns-a` and `tns-b`, their checks above, and this one. The mount of the other node is only released once neither pod uses it. In Grafana, *Explore*, `VictoriaLogs`, over the time of these checks:

  ```logsql
  _time:1h log_source:talos-service "talos-service":auditd denied !nfsrahead | stats by (node) count() as denials
  ```

  Expected: no line (`nfsrahead` [excluded](../nodes/evaluations.md#open-points)); `SELinuxVolumeDenials` not firing.

- [x] **Pod Security.** The test pods pass the `restricted` profile, as the application pods will:

  ```sh
  kubectl label --dry-run=server --overwrite ns debug pod-security.kubernetes.io/enforce=restricted
  ```

  Expected: no warning for a `tns-*` pod (other pods of `debug` may have some). Nothing changes: a dry run.

### Quota and expansion

- [x] **Fill to the quota.** Random data over the 1 GiB of the claim, in direct I/O: through the page cache, the NFS pages not yet committed by the NAS count in the 32 MiB of the pod, and the container is `OOMKilled`:

  ```sh
  kubectl -n debug exec tns-a -- sh -c 'dd if=/dev/urandom of=/data/fill bs=1M count=1200 oflag=direct; echo "exit $?"; df -k /data'
  ```

  Expected: `Disk quota exceeded` (or `No space left on device`), an exit code other than 0, `df` at 100 %. Two minutes later, the stats of the volume and the alert (`critical`: it notifies):

  ```sh
  curl -s localhost:8428/api/v1/query --data-urlencode 'query={__name__=~"kubelet_volume_stats_(capacity|used|available)_bytes",persistentvolumeclaim="tns-test"}' | jq -c '.data.result[] | [.metric.__name__, .metric.node, .value[1]]'
  curl -s localhost:8080/api/v1/alerts | jq -c '.data.alerts[] | select(.labels.persistentvolumeclaim == "tns-test") | [.name, .state, .labels.severity]'
  ```

  Expected: the three series of the node of `tns-a`, the capacity about 1 GiB, the available space near 0; `KubePersistentVolumeFillingUp` `firing`. On the NAS, the other datasets unaffected:

  ```sh
  zfs list -r -o name,used,avail,refquota "$D"
  ```

- [x] **Expand.** The test claim is not in Git: the same change of the request as a commit would make, applied by hand:

  ```sh
  PV=$(kubectl -n debug get pvc tns-test -o jsonpath='{.spec.volumeName}'); echo "$PV"
  kubectl -n debug patch pvc tns-test --type merge -p '{"spec":{"resources":{"requests":{"storage":"2Gi"}}}}'
  kubectl -n debug wait --for=jsonpath='{.status.capacity.storage}'=2Gi pvc/tns-test --timeout=5m
  kubectl get pv "$PV" -o jsonpath='{.spec.capacity.storage}{"\n"}'
  kubectl -n debug exec tns-a -- sh -c 'df -k /data; sha256sum /data/rwx.bin; rm /data/fill'
  ```

  Expected: the claim and the PV at `2Gi`; about 2 GiB in `df`, without a remount; the checksum unchanged. On the NAS:

  ```sh
  zfs get -H -o property,value refquota,tns-csi:capacity_bytes "$D/debug_tns-test"
  midclt call sharing.nfs.query "[[\"path\",\"=\",\"/mnt/$D/debug_tns-test\"]]" | jq '.[0] | {id, comment}'
  ```

  Expected: `refquota` `2G`; `tns-csi:capacity_bytes` and the comment of the export still at `1073741824` (the driver only updates the `refquota`). Note the `id` of the export for the retention. `KubePersistentVolumeFillingUp` resolves. In **TNS CSI Overview**: the expansion in *Operations by Type*, *Provisioned Capacity* at 2 GiB, `tns-test` in *Top Volumes by Size*.

### Retention

- [x] **After an expansion.** The claim and its PV deleted, then recreated with the new size:

  ```sh
  kubectl -n debug delete pod tns-a
  kubectl -n debug delete pvc tns-test
  kubectl delete pv "$PV"
  tns_pvc tns-test 2Gi
  kubectl -n debug describe pvc tns-test
  ```

  Expected: the claim `Pending`, an `AlreadyExists` event (size mismatch with the comment of the export). The workaround, on the NAS, with the `id` noted above:

  ```sh
  midclt call sharing.nfs.update <id> '{"comment": "CSI Volume: debug_tns-test | Capacity: 2147483648"}'
  zfs set tns-csi:capacity_bytes=2147483648 "$D/debug_tns-test"
  ```

  Expected: the claim `Bound` within a few minutes (the retries of the provisioner), on the same dataset:

  ```sh
  kubectl -n debug wait --for=jsonpath='{.status.phase}'=Bound pvc/tns-test --timeout=10m
  tns_pod tns-a 33:33 33
  kubectl -n debug exec tns-a -- sh -c 'cat /data/b.txt; sha256sum /data/rwx.bin'
  ```

  Expected: `immich` and the same checksum. The failed operations in the metrics, the series of `TNSCSIVolumeOperationErrors` ([failed operations](#8-tns-csi-dashboard-and-metrics)):

  ```sh
  curl -s localhost:8428/api/v1/query --data-urlencode 'query=sum by (operation, status) (tns_csi_volume_operations_total)' | jq -c '.data.result[] | [.metric.operation, .metric.status, .value[1]]'
  ```

  Expected: an `error` series for the creation refused; **Error Rate** shows it in Grafana.

- [x] **A PV switched to `Delete`.** The dataset stays (`deleteStrategy: retain`):

  ```sh
  PV=$(kubectl -n debug get pvc tns-test -o jsonpath='{.spec.volumeName}')
  kubectl patch pv "$PV" -p '{"spec":{"persistentVolumeReclaimPolicy":"Delete"}}'
  kubectl -n debug delete pod tns-a
  kubectl -n debug delete pvc tns-test
  kubectl get pv "$PV"
  ```

  Expected: the PV gone (`NotFound`) within a minute. On the NAS, the dataset and its export still there:

  ```sh
  zfs list "$D/debug_tns-test"
  midclt call sharing.nfs.query "[[\"path\",\"=\",\"/mnt/$D/debug_tns-test\"]]" | jq '.[0] | {id, comment}'
  ```

  Then the claim again, for the next checks: it binds directly (the comment is at 2 GiB) with the files.

  ```sh
  tns_pvc tns-test 2Gi
  kubectl -n debug wait --for=jsonpath='{.status.phase}'=Bound pvc/tns-test --timeout=2m
  tns_pod tns-a 33:33 33
  kubectl -n debug exec tns-a -- sha256sum /data/rwx.bin
  ```

### Rollback

- [x] **From a snapshot of the NAS.** A snapshot, a change, then a rollback with the pod stopped. On the NAS:

  ```sh
  zfs snapshot "$D/debug_tns-test@rollback-test"
  ```

  ```sh
  kubectl -n debug exec tns-a -- sh -c 'echo changed > /data/b.txt; echo new > /data/new.txt'
  kubectl -n debug delete pod tns-a
  ```

  ```sh
  zfs rollback "$D/debug_tns-test@rollback-test"
  ```

  `zfs rollback` refuses if the hourly task took a snapshot since: start again from the snapshot, never `-r` (it destroys the newer snapshots). Then:

  ```sh
  tns_pod tns-a 33:33 33
  kubectl -n debug exec tns-a -- sh -c 'cat /data/b.txt; ls /data'
  ```

  Expected: `immich`, no `new.txt`. On the NAS, `zfs destroy "$D/debug_tns-test@rollback-test"`.

### API interruption

- [x] **The controller denied the API, NFS untouched.** A temporary policy, by hand, not in Git: a deny with the address of the NAS (a deny takes no FQDN), and it overrides the FQDN rule of `tns-csi-controller-nas`.

  ```sh
  NAS=$(dig +short AAAA nas-01-dmz.shelltopia.net); echo "$NAS"
  kubectl apply -f - <<EOF
  apiVersion: cilium.io/v2
  kind: CiliumNetworkPolicy
  metadata:
    name: tns-test-deny-nas-api
    namespace: tns-csi
  spec:
    endpointSelector:
      matchLabels:
        app.kubernetes.io/name: tns-csi-driver
        app.kubernetes.io/component: controller
    egressDeny:
      - toCIDR:
          - $NAS/128
        toPorts:
          - ports:
              - port: "443"
                protocol: TCP
  EOF
  sleep 60
  curl -s localhost:8428/api/v1/query --data-urlencode 'query=tns_csi_websocket_connection_status' | jq -c '.data.result[] | [.metric.pod, .value[1]]'
  ```

  Expected: still `1`, the established connection survives the policy. Do not restart the controller: without the API, the driver exits after five connection attempts (about 75 seconds) and crash-loops, before serving its metrics or the CSI socket. The series disappears instead of `0`, so `TNSCSITrueNASDisconnected` does not fire, and the claims stay `Pending` without an error; the default rules cover that case ([observability](../observability/README.md)). Observed on 2026-12-01. Cut the established connection on the NAS instead, from the address of the controller (its pod address, or the ULA address of its node if masqueraded):

  ```sh
  kubectl -n tns-csi get pod -l app.kubernetes.io/component=controller -o wide
  ```

  ```sh
  ss -tn '( sport = :443 )'
  ss -K '( sport = :443 )' dst <address>
  ```

  `ss -K` works on the NAS: tried without the policy on 2026-12-01, the controller reconnected at once (one reconnection). Then, within a minute, the value at `0` (the query above) and `Reconnection attempt` in the logs of the controller (`kubectl -n tns-csi logs deploy/tns-csi-controller -c tns-csi-plugin`): the driver keeps running and retries. Then:

  ```sh
  kubectl -n debug exec tns-a -- sh -c 'set -C; echo during > /data/during.txt; sha256sum /data/rwx.bin'
  tns_pvc tns-test-api 1Gi
  kubectl -n debug describe pvc tns-test-api
  ```

  Expected: the mounted volume reads and writes; `tns-test-api` `Pending` with a provisioning error in its events. After 5 minutes, `TNSCSITrueNASDisconnected` `firing`:

  ```sh
  curl -s localhost:8080/api/v1/alerts | jq -c '.data.alerts[] | select(.name == "TNSCSITrueNASDisconnected") | [.state, .activeAt]'
  ```

  Then the policy removed:

  ```sh
  kubectl -n tns-csi delete ciliumnetworkpolicy tns-test-deny-nas-api
  kubectl -n debug wait --for=jsonpath='{.status.phase}'=Bound pvc/tns-test-api --timeout=10m
  ```

  Expected: `tns-test-api` `Bound`; the alert resolved; *WebSocket Status* and *Reconnections* in Grafana show the outage. On the NAS, a single dataset and a single export:

  ```sh
  zfs list -r -o name "$D" | grep -c debug_tns-test-api
  midclt call sharing.nfs.query | jq '[.[].path] | group_by(.) | map(select(length > 1))'
  ```

  Expected: `1` and `[]`. Then `tns-test-api` deleted with its PV, and its export and dataset removed by hand on the NAS (as in the [clean up](#clean-up)).

### Restarts

- [x] **Controller and node plugins.**

  ```sh
  kubectl -n tns-csi rollout restart deploy/tns-csi-controller ds/tns-csi-node
  kubectl -n tns-csi rollout status deploy/tns-csi-controller
  kubectl -n tns-csi rollout status ds/tns-csi-node
  kubectl -n debug exec tns-a -- sh -c 'set -C; echo after-restart > /data/after-restart.txt; sha256sum /data/rwx.bin'
  NODE=$(kubectl -n debug get pod tns-a -o jsonpath='{.spec.nodeName}')
  talosctl -n "$NODE" read /proc/mounts | grep -c tns.csi.io
  ```

  Expected: the rollouts complete; the volume reads and writes; `2`, the NFS mount of the staging path (`…/tns.csi.io/<hash>/globalmount`, one per volume and node) and its bind mount into the pod (`…/pods/<uid of tns-a>/…`). A stale mount is a third line: list them with `| awk '{print $2}'`.

- [x] **Node.** With two nodes, a reboot loses the etcd quorum: the API is unavailable until the node is back ([cluster](../cluster/runbook.md)). The pod moved to the other node first, then the node rebooted:

  ```sh
  NODE=$(kubectl -n debug get pod tns-a -o jsonpath='{.spec.nodeName}')
  kubectl cordon "$NODE"
  kubectl -n debug delete pod tns-a
  tns_pod tns-a 33:33 33
  kubectl -n debug get pod tns-a -o wide
  kubectl -n debug exec tns-a -- sha256sum /data/rwx.bin
  talosctl -n "$NODE" reboot
  ```

  Once the node `Ready` again:

  ```sh
  kubectl get nodes
  kubectl -n tns-csi get pods -o wide
  talosctl -n "$NODE" read /proc/mounts | grep tns.csi.io
  kubectl uncordon "$NODE"
  ```

  Expected: `tns-a` on the other node, the same checksum; after the reboot, the node plugin `Running` on the node and no mount of `tns.csi.io` left there.

- [ ] **NAS.** In a maintenance window: every NFS mount blocks during the outage, the static shares too (`media`, `groupware`). Before, the checksum:

  ```sh
  kubectl -n debug exec tns-a -- sha256sum /data/rwx.bin
  ```

  Restart the NAS from its UI. During the outage, `kubectl -n debug exec tns-a -- ls /data` blocks (hard mount; Ctrl-C). Once the NAS is up, before unlocking `vault/workloads`: the [locked check](#backups-and-restore) of Zerobyte if its test job exists. Then unlock `vault/workloads` (*Datasets*):

  ```sh
  kubectl -n debug exec tns-a -- sh -c 'set -C; echo after-nas > /data/after-nas.txt; sha256sum /data/rwx.bin'
  talosctl -n "$NODE" dmesg | grep -i 'nfs: server'
  curl -s localhost:8428/api/v1/query --data-urlencode 'query=tns_csi_websocket_connection_status' | jq -c '.data.result[] | [.metric.pod, .value[1]]'
  ```

  with `NODE` the node of `tns-a`. Expected: the I/O resumes without remount, the same checksum; `not responding`, then `OK` in the kernel log; the connection back at `1`. On the NAS, `midclt call sharing.nfs.query | jq '[.[].path] | group_by(.) | map(select(length > 1))'` gives `[]`. The pods of the static shares running again.

- [ ] **Chart upgrade.** At the next Renovate update of the chart, with `tns-test` and `tns-a` in place: once merged, the HelmRelease `Ready`, the controller and node plugins rolled, then the checksum, a write and the duplicate exports as above.

### Rebuild

- [ ] **Cluster lost, NAS intact.** The same-cluster rehearsal is the [retention](#retention): the claim and its PV deleted, as on a cluster rebuilt from Git, then the claim recreated, the expanded case included. A rebuild on a throwaway cluster needs one, not available: the same values of the chart (`clusterId`, the class, the key of the driver), the main cluster no longer writing the volume, then `tns_pvc tns-test 2Gi` there and the checksum.

### Backups and restore

Zerobyte on the NAS ([backups](../backups/bootstrap.md#3-nas-data-zerobyte)). A test volume and job `tns-test` on `debug_tns-test`, created in the UI, not on the jobs of the applications.

- [ ] **Source mount.** The dataset of a claim, created after the start of Zerobyte, visible in its container. On the NAS:

  ```sh
  docker ps --format '{{.Names}}' | grep -i zerobyte
  docker inspect <container> | jq '.[0].Mounts[] | {Source, Destination, RW, Propagation}'
  docker exec <container> ls -la <destination of the nfs parent>/debug_tns-test
  ```

  Expected: the parent mounted read-only; the files of the dataset (`b.txt`, `rwx.bin`), not an empty folder. Empty: the child dataset is not seen through the mount of the parent (propagation), a decision before the migration ([questions](nfs.md#questions)).

- [ ] **Backup.** In the Zerobyte UI: a volume `tns-test` on the path of `debug_tns-test` in the container, a job `tns-test` to `restic-nas`, run by hand. Expected: a snapshot with `b.txt` and `rwx.bin` (about 10 MiB), listed from the repository in B2.

- [ ] **Locked.** At the NAS restart above, before unlocking `vault/workloads`: the job `tns-test` run by hand. Expected: a failure, not a snapshot of an empty folder. A snapshot: the jobs need a check of the source before the backup.

- [ ] **Restore to new storage.** From B2, independently of the dataset and its snapshots: download the snapshot from the Zerobyte UI, then into a new claim:

  ```sh
  tns_pvc tns-restore 1Gi
  kubectl -n debug wait --for=jsonpath='{.status.phase}'=Bound pvc/tns-restore --timeout=2m
  tns_pod tns-r 33:33 33 tns-restore
  kubectl cp <extracted folder> debug/tns-r:/data/restore
  kubectl -n debug exec tns-r -- sh -c 'ls -lnR /data/restore; sha256sum /data/restore/rwx.bin'
  ```

  Expected: the files, the checksum of `rwx.bin`. Then, in Zerobyte, the snapshots of `tns-test` forgotten, the job and the volume deleted. The exclusions of the `documents` job and the restore of the files with their database ([recovery](nfs.md#recovery-decisions)) are checked at the migration of each application.

### Clean up

- [x] **Claims, PVs, exports and datasets.** The driver never deletes a dataset:

  ```sh
  kubectl -n debug delete pod -l app.kubernetes.io/name=tns-test
  kubectl get pv | grep debug/
  kubectl -n debug delete pvc tns-test tns-restore tns-test-api --ignore-not-found
  kubectl delete pv <pv>...
  ```

  Then on the NAS, *Shares › NFS*, the exports of the `debug_*` datasets, then *Datasets*, the datasets themselves:

  ```sh
  zfs list -r -o name "$D"
  ```

  Expected: no `debug_*` dataset left; the parent `nfs` empty.
