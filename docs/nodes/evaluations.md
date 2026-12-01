# Nodes: evaluations and open points

The choices considered and set aside, the studies still to do, and what is still to check or watch. The resulting configuration is in [README.md](README.md).

## Rejected options

| Option | Why not |
| --- | --- |
| talhelper | Unmaintained. |
| Omni, Cluster API, a Terraform provider for Talos | Not used: the machine configs are plain documents templated with minijinja, driven by the `just talos` recipes. |
| topf | Not adopted for now, see [secrets](../secrets/evaluations.md#replacing-the-talos-recipes-with-topf). |
| The Microsoft Secure Boot certificates | Enrolling only the Sidero Labs keys means the machine only boots images signed by Sidero Labs. The onboard devices are part of the firmware and need no option ROM ([Secure Boot](README.md#secure-boot-and-encryption)). |
| A Talos ingress firewall | OPNsense filters everything entering the nodes subnet, and the Cilium host firewall the traffic of the pods, see [network](../network/evaluations.md#rejected-options). |

## Disk selectors

The SATA SSDs are selected by WWID because Talos v1.14 leaves the serial of SATA disks empty: it reads the serial from sysfs, where libata does not expose it, and its fallback (udev `ata_id`/`scsi_id` helpers) only runs for the `ata` and `scsi` transports, not for `sata` (AHCI controllers). The WWID is the WWN written in the drive by the manufacturer (`naa.5…`), as unique and stable as the serial.

The NVMe SSDs are selected by serial number, and the NIC by its permanent MAC address.

## Remote node management

Study a way to power cycle a node remotely and, ideally, to see its console without a working OS. A cold power cycle is the only fix found for the [TPM unlock failure](#open-points) seen once on kube-01, and with 3 nodes a stuck node should not need a trip to the rack.

- **Intel AMT**: power control and remote KVM out of band. Needs a vPro chipset and CPU (check in the MEBx, `Ctrl+P` at boot), on each node. Very privileged and on the same NIC as Talos: strong password in 1Password, TLS if possible, OPNsense rules so that only the admin workstation reaches the AMT ports (16992-16995, 664). Clients: MeshCommander, `amtterm`/`wsman`.
- **A smart plug** (local API, no cloud) per node with *AC Recovery: Power On* in the firmware: power only. Or a PiKVM-like device for the console.

Once chosen, document the procedure in the [runbook](runbook.md#rebuilding-a-node).

## Open points

| Topic | Notes |
| --- | --- |
| Watchdog | `watchdog0` exists and is armed on kube-01 and kube-03 under Talos ([BIOS checklist](bootstrap.md#1-hardware-and-bios)). |
| `nfsrahead` | siderolabs/extensions#1255 moves its configuration to `/etc/nfs.conf` (`talos/patches/nfs.yaml` is ready for it). The [read-ahead](runbook.md#checking-the-nfs-read-ahead) was `16000` KiB on a kube-03 NFS 4.2 mount on 2026-11-18, the expected embedded default. Check it again once the extension reads the configuration and before enforcing SELinux. The extension ships `/usr/local/libexec/nfsrahead` without an SELinux label (`unlabeled_t`): the udev rule of nfs-utils runs it for each new block device (`SUBSYSTEM=="bdi"`, NFS or not, a new DRBD volume too), and each run is an `execute` denial of `udev_t`, seen on 2026-11-13 on kube-01 and kube-03. Harmless while permissive; once enforcing, the NFS read-ahead is no longer set, silently. Known upstream: the extensions have no SELinux policy yet ([siderolabs/extensions#1334](https://github.com/siderolabs/extensions/issues/1334), on another extension, "some work going on"). Excluded from `SELinuxVolumeDenials` ([alerting](../observability/README.md#alerting)); to check again before enforcing. |
| SELinux enforcing | The AVC denials of 7 days (2026-11-24 to 2026-12-01, permissive, `nfsrahead` excluded), each refused once enforcing. Volumes: `network_fs_t` (NFS mounts without context, fixed by the [`ephemeral_t` context](../storage/README.md#decisions)), from the pods, the kubelet (`fsGroup`) and the mounts of the TNS CSI node plugin. With the context, `mount.nfs` is still denied `relabelfrom` on `network_fs_t`: the policy only allows a CSI mount with a context from `fs_t`, the label of the block filesystems (`cri.cil`), and NFS mounts of a node plugin would fail once enforcing; excluded from `SELinuxVolumeDenials`. Not volumes, alerted by nothing: the LVM commands of the LINSTOR satellite (`lvs`, `lvcreate`, `lvremove`) writing `run_t` (`/run`) and using SysV semaphores; `cilium-agent` `bpf prog_run` on `pod_containerd_t` and `sys_containerd_t`; the kubelet `connectto` a `pod_t` socket (a CSI plugin); `node_exporter` reading `udev_run_t` and the `getattr` of `rootfs_t` and `k8s_conf_t`; `mount` `setsched` on `kernel_t`. Talos cannot extend its policy: an issue upstream for each, then SELinux enforcing once they are allowed. Permissive logs a denial once per cache entry: the counts do not measure the frequency. |
| Talos firmware updates | Announced by Sidero Labs: to use for the BIOS updates. The disk encryption is not bound to the firmware measurements. |
| Firmware reset to the factory Secure Boot keys | Some BIOS updates do it: enroll the Sidero Labs keys again before booting Talos. |
| SATA serial | Talos does not detect the serial of SATA disks behind AHCI controllers (transport `sata`). If fixed upstream, the SATA SSDs could go back to serial selectors (optional, the WWID is as good, [why](#disk-selectors)). |
| `EthernetConfig` alias | `EthernetConfig` does not resolve link aliases (v1.14.4, the name is passed as is to ethtool), the node files use the kernel interface names (`enp2s0`, `eno1`). If fixed upstream, move it back to `patches/network.yaml.j2` with `name: lan0`. |
| TPM unlock failure | Once, on kube-01, the first boot after the upgrade to the schematic with `drbd` could not unlock `STATE` (`no signatures matching PCR SHA256 digest found in signature JSON`, then `no handlers available to get encryption keys from`). A cold power cycle fixed it. Not reproduced afterwards: several reboots of kube-01 (same PCR 11 value every time), reboots and the same upgrade on kube-03. Fast Boot is off (*Thorough*) on both. Keep a console at hand during the next Talos upgrades; if it happens again, note the boot (first one after an upgrade or not) and the console lines before the error, then report it to Sidero Labs. |
| Dell firmware | *Microsoft UEFI CA* disabled on kube-01 (*Enable for Option ROM* not needed, the iGPU test pod works). Same on kube-03 if its firmware offers the option. |
| Remote power cycle and console | [To study](#remote-node-management). |
| Default address of the node | The `default` `NodeAddress` of Talos is the `cilium_host` address (`10.244.x`) on both nodes, so `/etc/hosts` maps the node name to it. No visible effect so far; to understand (the selection of the default address, a `machine.network` setting) before it matters. |
| `apid` and a changed GUA prefix | After the change of the GUA prefix of the nodes subnet (2026-11-06), `apid` of kube-03 kept dialing its old GUA for itself (`-e kube-03 -n kube-03` timed out, `-e kube-01 -n kube-03` worked); the old address stayed in its `accumulative` `NodeAddress`. `apid` cannot be restarted through the API; a reboot fixed it. Workaround without a reboot: `-e kube-01.shelltopia.net`. |
| Reboot stuck on the encrypted volume | At the reboot of kube-03 (2026-11-09), the node stayed in *rebooting* for a while, the dashboard showing `error closing encrypted volume mapped to ...` for `r-storage` (the NVMe raw volume of LINSTOR), then rebooted. The logs cannot show it: Vector stops before the shutdown (last pod log of kube-03 at 20:18:37, the Talos and kernel logs before 20:25:40 are the replay of the new boot). What the metrics show: the 3 Primary DRBD resources of kube-03 moved to kube-01 at the drain (20:19-20:20), but the 4 DRBD connections from kube-01 to kube-03 stayed `Connected` until 20:25:15, just before the reboot. The DRBD resources were still configured in the kernel of kube-03 (as Secondary) when Talos tried to close `r-storage`. Hypothesis, unverified: their backing LVs (LVM thin pool on `/dev/mapper/luks2-r-storage`) kept the device busy until a timeout. At the next reboot: check `drbdsetup status` in the satellite pod before and after the drain, and follow `talosctl -n kube-03 dmesg -f` (or the console) during the shutdown. |
