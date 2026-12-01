# Roadmap

What is left to build on the Kubernetes cluster, and the questions still open. The decisions already made are in the `README.md` of each [topic](README.md#topics), with the status of each part. The manual steps of the first bootstrap are in [first-bootstrap.md](first-bootstrap.md). What is done is not listed here.

## Current state

| Area | Status |
| --- | --- |
| Talos machine configs (`talos/`) | Done: Secure Boot, TPM disk encryption, disks and NIC selectors, dynamic network, NTP, NUT, watchdog, i915, DRBD, image verification, Pod Security `restricted` by default ([checks](cluster/bootstrap.md#pod-security)), kubelet serving certificates, OIDC authentication. |
| Bootstrap (`bootstrap/`, `just bootstrap cluster`) | Done: Cilium (+ BGP and LB pools), CoreDNS, Spegel, kubelet-csr-approver, External Secrets, Flux, and the CRDs of the monitors. |
| GitOps (`kubernetes/apps`) | In use: the bootstrap components, cert-manager, Envoy Gateway and the Gateways, the application DNS, the storage (LINSTOR, static NFS, TNS CSI), the backups of the volumes (VolSync), the observability stack (stages 1 to 5) and the cluster tools (metrics-server, VPA, Goldilocks, Reloader, Headlamp, the Flux web UI). Cilium network policies enforced. The status of each is in its [topic](README.md#list). |
| OpenTofu (`tofu/`) | States in B2 (encrypted, no locking). `backblaze`: buckets and keys of the backups, applied, keys pushed to 1Password. `cloudflare`: records not managed from the cluster (mail, CAA, PikaPods), SSL settings and DNSSEC, applied. |
| First bootstrap | In progress, with kube-01 and kube-03 only. No application migrated yet. |

## Order of work

The sections of [To implement](#to-implement) are by topic, in the order they are first needed. The detail of each step is in the `bootstrap.md` of its topic.

1. **Platform, before the applications move.** What is cheap to do on an empty cluster and painful to retrofit on 30 applications:
   - [Backups](#backups): NAS data with Zerobyte (independent of the cluster, also needed by the dynamic NFS checks).
   - [Storage](#storage): the last checks of the dynamic NFS, before Nextcloud and Immich.
   - [PostgreSQL](#postgresql): CloudNativePG and its backups, before the applications that have a database.
   - [Ingress](#ingress): the pinned addresses of the Gateways.
   - The follow-up passes of [Observability](#observability) and [Cluster tools](#cluster-tools) (alert noise, volume and resource sizes).
2. **[Migration](#migration).** `home` first (it becomes kube-02, and the 2-node etcd has no fault tolerance until then), then the Hetzner VM.
3. **After kube-02 joins.** The items marked *once kube-02 joins*: [Observability](#observability), [Storage](#storage) and [Backups](#backups) tests, the end of the [Ingress](#ingress) migration, the descheduler, and the whole of [Upgrades](#upgrades) (PDBs, power outage test, Renovate, tuppr), then the first Talos upgrades.
4. **Later.** [Kubernetes recipes](#kubernetes-recipes) and [Remote node management](#remote-node-management).

## To implement

### Observability

Architecture and status: [observability/README.md](observability/README.md#status), the stages in [observability/bootstrap.md](observability/bootstrap.md). Stages 1 to 5 are deployed.

- [ ] The noise pass of the alerts, two weeks after stage 4 ([stage 4](observability/bootstrap.md#4-alert-rules-and-the-dead-mans-switch), [open points](observability/evaluations.md#open-points)), and the volume sizes checked against the growth. Then remove `volsync-monitor` and its healthchecks.io check, replaced by the VolSync alerts ([backups](backups/README.md#monitoring)).
- [ ] The alert pass of the external devices, from the measures of the week ([stage 5](observability/bootstrap.md#5-external-devices)).
- [ ] The NAS metrics (`node_exporter`, `smartctl_exporter`), with the NAS platform work ([Backups](#backups)); `gw-01` with the [LTE backup](network/lte-backup.md).
- [ ] Once kube-02 joins: enable `KubeCPUOvercommit` and `KubeMemoryOvercommit` again, and test the loss of a node holding `VMSingle` or `VLSingle` (no gap in the data, Vector delivering its buffer, Grafana back in a few minutes).

### Cluster tools

Plan: [cluster-tools.md](cluster-tools.md).

- [ ] The check of the resource usage two weeks after the sizing of 2026-11-14 ([plan](cluster-tools.md#3-sizing)).
- [ ] Once a viewer account exists: its login in Headlamp and in the Flux web UI, its rights checked with `kubectl auth can-i` ([Headlamp](cluster/bootstrap.md#headlamp), [Flux web UI](cluster/bootstrap.md#flux-web-ui)).
- [ ] At the next `FluxResourceNotReady`: the link of the Flux web UI at the end of the Pushover message ([checks](cluster/bootstrap.md#flux-web-ui)).
- [ ] Once kube-02 joins: descheduler and `topologySpreadConstraints`: spread the replicas of an application over the nodes, and rebalance the pods after a node comes back (reboot, upgrade, kube-02 joining). To be coherent with the LINSTOR volumes (the pod should follow a replica) and the `ImageLocality` choice of Spegel. Also `RemoveFailedPods` for the pods left `Failed` by a node shutdown ([plan](cluster-tools.md#6-descheduler), [cluster](cluster/evaluations.md#open-points)).

### Backups

Architecture and status: [backups/README.md](backups/README.md#status). The volumes are backed up by VolSync, no real application uses it yet.

- [ ] NAS data: Doco-CD on the NAS, bootstrapped by Ansible ([nas](nas/bootstrap.md)), then Traefik, dnsweaver and oauth2-proxy for the web UIs, then Zerobyte ([checklist](backups/bootstrap.md#3-nas-data-zerobyte)), then stop autorestic and delete the old buckets. Independent of the cluster, can be done at any time.
- [ ] PostgreSQL: Barman Cloud plugin of CloudNativePG, implemented with CNPG, before the applications that have a database. Network policies: the operator and the plugin reach the instances in the namespaces of the applications, which needs an exception for them (in the baseline or per cluster).
- [ ] The bucket rebuild at a past date, on a new throwaway bucket ([procedure](backups/runbook.md#recovery-after-a-deletion-of-the-backups), [open point](backups/evaluations.md#open-points)).
- [ ] Once kube-02 joins: the [node down test](backups/bootstrap.md#2-test-volsync) of VolSync.
- [ ] Once applications use VolSync: the [Pod Security check](cluster/bootstrap.md#pod-security) of the movers, automated restore tests in a throwaway namespace, and a monitor of the content of the repositories: the healthchecks checks watch the jobs, not the repositories, so a malicious `forget` would go unnoticed. Check the number and age of the snapshots of each repository, compared with the previous run.

### Storage

Architecture and status: [storage/README.md](storage/README.md#status).

- [ ] LINSTOR GUI: the check that Cilium drops the direct access of the `external` Gateway proxy to the controller ([plan](storage/bootstrap.md#6-linstor-gui)).
- [ ] Dynamic NFS (TNS CSI), before migrating Nextcloud and Immich ([plan](storage/nfs.md#4-validation-and-recovery)): the check of `TNSCSIVolumeOperationErrors`, the NAS restart (maintenance window), a chart upgrade (next Renovate update), the rebuild rehearsal, and the Zerobyte backup and restore once [Zerobyte](#backups) is deployed.
- [ ] Static NFS: the access and permissions of `media` and `groupware`, with their first applications ([checks](storage/bootstrap.md#5-static-nfs-claims)).
- [ ] Once kube-02 joins: the tie-breakers of the existing volumes, then the [failover test](storage/bootstrap.md#3-failover-test).

### PostgreSQL

- [ ] A PostgreSQL cluster with CloudNativePG, before the applications that have a database: the operator, then the cluster, with its backups ([Barman Cloud plugin](#backups)). To decide first: one cluster shared by the applications or one per application, the number of instances, and the storage class (`local`, CloudNativePG replicating itself). Its metrics and alerts as for the other components ([alerting](observability/README.md#alerting)).

### Migration

- [ ] Move the services of `home`, then turn it into kube-02 ([procedure](nodes/runbook.md#adding-kube-02)). Until then, the 2-node etcd has no fault tolerance. For each migrated name: HAProxy rules to the external Gateway and DNS records ([ingress/runbook.md](ingress/runbook.md#migrating-a-name-from-home)). Per-route needs: basic authentication (`SecurityPolicy` on the route), Plex over HTTPS to its backend (or *Secure connections: Preferred*).
- [ ] Move the services of the Hetzner VM, then delete the VM.
- [ ] For each application, [Pod Security](cluster/README.md#pod-security) `restricted` ([conventions](conventions.md#pod-security)): an image that runs as non-root, its UID and GID in the manifest, its data `chown`ed to them when copied to its volume (the Podman containers ran as root), the NAS shares through static PersistentVolumes. Otherwise a namespace at `baseline`, with the reason in a comment.
- [ ] Evaluate user namespaces (`hostUsers: false`) per application: root in the container is mapped to an unprivileged UID of the node, so an image that starts as root could stay as is ([cluster](cluster/README.md#pod-security)). First test a real pod with a LINSTOR volume ([open point](cluster/evaluations.md#open-points)). Not for the pods that mount a NAS share (no idmapped mounts on NFS) nor the `hostNetwork` ones; the s6-overlay and linuxserver.io images still need `baseline` (capabilities `CHOWN`, `SETUID`, `SETGID`).
- [ ] Replace calibre (KasmVNC) with another application.
- [ ] For each migrated service, decide whether it must keep running or be stopped (KEDA scale to 0) or cut off from the Internet (Cilium `egressDeny`) while the cluster runs on the LTE backup, and label it accordingly ([lte-backup.md](network/lte-backup.md#workloads-during-a-failover)). Plex and the other stateful applications that must not stay reachable are stopped.
- [ ] Rewrite `README.md` once the Fedora CoreOS hosts are gone (it still describes their setup). Ansible stays for the bootstrap of the NAS ([nas](nas/README.md#bootstrap-ansible-then-doco-cd-updates-itself)).

### Ingress

- [ ] Pin the addresses of the Envoy Services of both Gateways (`lbipam.cilium.io/ips`, [conventions](conventions.md#loadbalancer-addresses)) to the ones they have today, checked first: `.1` of the `internal` pool, the first address of the `external` pool ([reference](reference.md#pinned-loadbalancer-addresses)).
- [ ] Once `home` is migrated (see [Migration](#migration)): IPv4 port forwarding 80/443 to the external Gateway instead of HAProxy, removal of the PROXY protocol listeners, and HTTP/3 on the external Gateway ([procedure](ingress/runbook.md#removing-haproxy)).
- [ ] Once the reading of the NSA advisory of December 2026 is confirmed: drop the 256-bit curves, `[X25519MLKEM768, P-384]` in the three `ClientTrafficPolicy`s and `["X25519MLKEM768", "CurveP384"]` in the Traefik of the Fedora CoreOS hosts (`common.toml.j2`), then check that HTTP/3 refuses `X25519` alone ([post-quantum](ingress/evaluations.md#post-quantum)).

### Upgrades

All of it waits for kube-02: rebooting one of the two etcd members loses the quorum for the duration of the reboot, and the PDB and DRBD checks need three nodes to mean anything. Until then, the upgrades stay manual (`just talos upgrade-node` / `upgrade-k8s`).

- [ ] `PodDisruptionBudget`s for the components that must not go down together during a drain (Envoy Gateway, CoreDNS, the LINSTOR controller, CloudNativePG clusters), and the drain order with DRBD: a node must not be drained or rebooted while the resources it holds are not `UpToDate` on the others. Test a manual Talos upgrade with it before automating.
- [ ] At the first Talos upgrade: the Spegel mirror kept on the nodes ([checks](cluster/bootstrap.md#spegel)).
- [ ] Test the [power outage](nodes/runbook.md#power-outage) path end to end: NUT shutdown, then restart of the three nodes (TPM unlock, DRBD resynchronization, Flux catching up).
- [ ] Deploy Renovate in the cluster (GitHub token through ESO). Automerge of the minor and patch updates, except the minors of Cilium, Envoy Gateway, Piraeus and Flux (their patches only): their minors can change the network, the storage or the deployments, including what the network policies rely on. No automerge at all for `victoria-metrics-k8s-stack` (0.x, breaking changes between versions, [observability](observability/evaluations.md#victoria-metrics-k8s-stack-or-separate-releases)).
- [ ] Decide where the Talos and Kubernetes versions live ([open decisions](#open-decisions)) and update `.renovaterc.json5`: its package rules still describe manual upgrades with `just talos upgrade-node` / `upgrade-k8s`.
- [ ] Deploy tuppr in `system-upgrade` (Talos API access already allowed for this namespace, role `os:admin`), with the PDBs and the DRBD check above in place. Network policies: TCP 50000 from its pods in `kubernetes/apps/kube-system/cilium/policies/host.yaml`.

### Kubernetes recipes

- [ ] The planned `just kube` recipes, ideas taken from [onedr0p/home-ops](https://github.com/onedr0p/home-ops/blob/main/kubernetes/mod.just) ([list](cluster/runbook.md#the-just-kube-recipes)).

### Remote node management

- [ ] Study a way to power cycle a node remotely and, ideally, to see its console without a working OS (Intel AMT, smart plug, PiKVM-like device): [nodes/evaluations.md](nodes/evaluations.md#remote-node-management).

## Open decisions

| Topic | Options | Notes |
| --- | --- | --- |
| Talos/Kubernetes version source | `talos/vars.yaml` (+ mise) or tuppr resources | Renovate should bump both in the same PR, or one should reference the other. |
| Renovate in the cluster | Renovate operator, plain CronJob | GitHub App or fine-grained token. |
| Cluster endpoint | DNS round-robin (current) | `kubectl` may wait for a timeout when a node is down. A VIP would need a fixed address in the nodes subnet, against the "dynamic" rule of the network. |

## To check or watch

The points of each topic are kept in its `evaluations.md`.

- [ ] Network: ECMP and multi-WAN on OPNsense, the NAS *Pre Init* script, the ISP prefix change, the Milkywan WireGuard tunnel (in place, left: DNS), Cilium `bpf.masquerade`: [network/evaluations.md](network/evaluations.md#open-points).
- [ ] Nodes: watchdog, `nfsrahead`, Talos firmware updates, firmware reset to the factory Secure Boot keys, serial of SATA disks, `EthernetConfig` alias, TPM unlock failure seen once on kube-01, Dell *Microsoft UEFI CA*, reboot of kube-03 stuck on `error closing encrypted volume` (`r-storage`): [nodes/evaluations.md](nodes/evaluations.md#open-points).
- [ ] Cluster: Intel DRA driver, network policies (Talos host DNS), drops seen by Hubble without a verdict of the policies (`UNKNOWN_L3_TARGET_ADDRESS` at the deployments, `FORBIDDEN_ICMPV6_MESSAGE` from `kube-apiserver`), pods kept after a node shutdown: [cluster/evaluations.md](cluster/evaluations.md#open-points).
- [ ] Storage: LINSTOR thin pool oversubscription, Talos and the LINSTOR VG, Piraeus `talos-loader-override`, restarts of the LINSTOR controller (lost lease, `linstorControllerOffline`): [storage/evaluations.md](storage/evaluations.md#open-points).
- [ ] Ingress: Envoy Gateway listeners after an upgrade (`ecdhCurves`): [ingress/evaluations.md](ingress/evaluations.md#open-points).
- [ ] Backups: Kopiur, to look at again in early 2027 ([checklist](backups/evaluations.md#kopiur-evaluated-to-revisit)).
- [ ] Token expirations: Docker Hub, GitHub (Flux, Renovate), Cloudflare (cert-manager, external-dns, cloudflare-ddns, OpenTofu), see the [tokens to renew](secrets/runbook.md#tokens-to-renew).
- [ ] Workstation 1Password service account: rotate its token every 30 days (`opsa` warns 5 days before and refuses to run past the limit), see [secrets/runbook.md](secrets/runbook.md#rotating-the-workstation-token).
