# Reference

The names, addresses, ports, namespaces, items and schedules scattered in the topics, in one place. Each table says where the thing is described: that document is the one to update, this page only collects it.

## Domains and names

| Name | Use | Described in |
| --- | --- | --- |
| `shelltopia.org` | The services: every application name, served by the wildcard certificate `*.shelltopia.org` | [ingress](ingress/README.md#certificate) |
| `shelltopia.net` | The infrastructure: nodes, firewall, NAS, NTP, UPS | [network](network/README.md#nodes-subnet) |
| `kube-01`, `kube-02`, `kube-03` (`.shelltopia.net`) | The nodes, A and AAAA records (IPv4 and ULA addresses) with their PTR | [network](network/README.md#names) |
| `kubecluster-01.shelltopia.net` | The cluster endpoint: DNS round-robin, one AAAA per node, API on port 6443 | [network](network/README.md#principles) |
| `gateway-external.kubecluster-01.shelltopia.net` | Entry name of the external Gateway, target of the public CNAMEs | [dns](dns/README.md#public-external-dns-and-cloudflare-ddns) |
| `syslog.kubecluster-01.shelltopia.net` | The Vector aggregator: syslog of the devices. Unbound host overrides, `A` and `AAAA` to its pinned addresses | [observability](observability/README.md#logs) |
| `ntp-01.shelltopia.net`, `ups-01-dmz.shelltopia.net` | NTP (OPNsense) and NUT server (the NAS) of the nodes | [network](network/README.md#principles) |
| `nas-01-dmz.shelltopia.net` | NAS on the nodes subnet, AAAA only; NFS server | [network](network/README.md#nas-no-asymmetric-path), [storage plan](storage/nfs.md#shares-and-test) |
| `<app>.nas-01.shelltopia.net` | The web UIs of the containers of the NAS: Unbound host overrides written by dnsweaver, `A` and `AAAA` to the address of Traefik, wildcard certificate `*.nas-01.shelltopia.net` | [nas](nas/README.md#names-appnas-01shelltopianet-by-dnsweaver) |

## Addresses

| What | IPv4 | IPv6 | Described in |
| --- | --- | --- | --- |
| Nodes subnet | `192.168.15.0/24` | `fd38:4c4d:8f66:f::/64` (ULA), `2a0e:e701:2132:f::/64` (GUA, Milkywan /48) | [network](network/README.md#nodes-subnet), the IP addresses of the kubelet certificates ([cluster](cluster/README.md#kubelet-serving-certificates)) |
| `kube-01`, `kube-02`, `kube-03` | `192.168.15.11`, `.12`, `.13` | EUI-64 ULA addresses, in the table of the nodes subnet | [network](network/README.md#nodes-subnet) |
| `internal` LB pool | `192.168.19.0/25` | `fd38:4c4d:8f66:13::/64` | [network](network/README.md#bgp) |
| `external` LB pool | `192.168.19.128/25` | `2a0e:e701:2132:13::/64` (GUA, Milkywan /48) | [network](network/README.md#bgp) |
| Milkywan WireGuard tunnel (`wg2`) | `10.1.6.20/30`, routed `45.13.104.160` | `2a0b:cbc0:7:1::c/126`, routed `2a0e:e701:2132::/48` | [network](network/milkywan.md) |
| Pods | `10.244.0.0/16` | `fd1b:654d:9afe:100::/56` | [cluster](cluster/README.md#cluster-ranges) |
| Services | `10.96.0.0/12` | `fd1b:654d:9afe:200::/112` | [cluster](cluster/README.md#cluster-ranges) |
| Cluster DNS | `10.96.0.10` | `fd1b:654d:9afe:200::a` | [cluster](cluster/README.md#coredns) |
| NAS main interface | `192.168.14.0/24` | `fd38:4c4d:8f66:e::/64` | [network](network/README.md#nas-no-asymmetric-path) |
| Traefik of the NAS (macvlan on `vlan14`) | `192.168.14.<x>`, to allocate outside of the DHCP pool | `fd38:4c4d:8f66:e::<x>`, same host part | [nas](nas/README.md#reverse-proxy-traefik-on-its-own-address) |

The cluster ranges and the Milkywan /48 are permanent, the ISP GUA prefix of the LAN may change: [what to update](network/runbook.md#ipv6-prefix-change). A manifest or a Talos patch only holds an address of this section where its tool takes no name ([conventions](conventions.md#addresses)).

BGP: OPNsense is AS `64512`, the nodes share AS `64513` ([network](network/README.md#bgp)).

### Pinned LoadBalancer addresses

Every LoadBalancer Service pins its addresses (`lbipam.cilium.io/ips`), allocated here first ([conventions](conventions.md#loadbalancer-addresses)). The same host part in both families.

| Service | Pool | IPv4 | IPv6 | Depends on it | Described in |
| --- | --- | --- | --- | --- | --- |
| Envoy, `internal` Gateway | `internal` | `192.168.19.1` | `fd38:4c4d:8f66:13::1` | The names of the applications (k8s-gateway), the OPNsense rules of the clients. Still dynamic, [to pin](roadmap.md#ingress) | [ingress](ingress/README.md#overview) |
| Vector aggregator (`syslog`) | `internal` | `192.168.19.2` | `fd38:4c4d:8f66:13::2` | Host overrides `syslog.kubecluster-01.shelltopia.net`, the OPNsense rules of the device VLANs | [observability](observability/README.md#logs) |
| k8s-gateway | `internal` | `192.168.19.53` | `fd38:4c4d:8f66:13::53` | The Unbound query forwarding of `shelltopia.org` | [dns](dns/README.md#internal-k8s-gateway) |
| Envoy, `external` Gateway | `external` | `192.168.19.129` | `2a0e:e701:2132:13::1` (GUA, expected, to check once the pool is applied) | The HAProxy backends, the `wg2` rules of OPNsense. Still dynamic (IPv4 checked on 2026-11-02), [to pin](roadmap.md#ingress) | [ingress](ingress/README.md#overview) |

## Ports

| Port | From, to | Described in |
| --- | --- | --- |
| TCP 50000 (Talos API), 6443 (Kubernetes API) | Administration subnets → nodes | [network](network/bootstrap.md#3-firewall) |
| TCP and UDP 53, UDP 123 | Nodes → OPNsense (DNS, NTP) | [network](network/bootstrap.md#3-firewall) |
| TCP and UDP 53 | Nodes → public resolvers of Cloudflare (DNS-01 checks of cert-manager) | [network](network/bootstrap.md#3-firewall) |
| TCP 3493 | Nodes → NUT server | [network](network/bootstrap.md#3-firewall) |
| TCP 2049 | Nodes → NAS (NFS 4.2: the static shares and the TNS CSI volumes), on the nodes subnet, from a port under 1024 | [storage](storage/nfs.md#storageclass) |
| TCP 443 | TNS CSI controller (FQDN policy) and node plugins (host network) → TrueNAS API (`wss://`) | [storage](storage/nfs.md#answers) |
| TCP 179 | Nodes → OPNsense (BGP) | [network](network/bootstrap.md#3-firewall) |
| TCP 80 and 443, UDP 443 (internal Gateway only) | Clients → Gateways | [ingress](ingress/README.md#overview) |
| TCP 8080 and 8443 | HAProxy → external Gateway (PROXY protocol, until `home` is migrated) | [ingress](ingress/README.md#ipv4-from-the-internet) |
| TCP and UDP 53 | Unbound → k8s-gateway | [dns](dns/README.md#internal-k8s-gateway) |
| TCP 3366 (LINSTOR satellite), 7000-7999 (DRBD), 9942 (drbd-reactor metrics) | Between the nodes | [storage](storage/README.md#decisions) |
| TCP 30020 (NodePort), TCP and UDP 5001 (libp2p) | Node → local Spegel, Spegel → Spegel | [cluster](cluster/README.md#spegel) |
| TCP 6443, TCP and UDP 53 (Talos host DNS) | Pods → nodes, the only node ports open to every pod (host firewall) | [cluster](cluster/README.md#network-policies) |
| TCP 19808 | Kubelet → health probe of the TNS CSI node plugin (host network; 9808 is taken) | [storage](storage/bootstrap.md#7-dynamic-nfs-test) |
| TCP 8080 | `VMAgent` → TNS CSI controller metrics | [storage](storage/bootstrap.md#8-tns-csi-dashboard-and-metrics) |
| TCP 2137 | `internal` Gateway proxy → TNS CSI dashboard; direct traffic from `VMAgent`, the `external` proxy and the nodes (`hostNetwork` pods) is denied | [storage](storage/bootstrap.md#8-tns-csi-dashboard-and-metrics) |
| TCP 3366 | LINSTOR controller pod → satellites (host network) | [cluster](cluster/README.md#network-policies) |
| TCP 3370 | LINSTOR clients, the `internal` Gateway proxy and `VMAgent` → controller (API, GUI and metrics); direct traffic from the `external` proxy is denied | [storage](storage/bootstrap.md#6-linstor-gui) |
| TCP 4244 | Hubble Relay → Hubble server of each Cilium agent | [cluster](cluster/README.md#network-policies) |
| TCP 4245 | Workstation → Hubble Relay, through `kubectl port-forward` (`hubble -P`) | [cluster](cluster/runbook.md#network-policies) |
| TCP 10250 (kubelet), 2381 (etcd), 10259 (scheduler), 10257 (controller-manager), 9100 (node-exporter), 9962 (Cilium agent), 9963 (Cilium operator), 9965 (Hubble), 9942 (drbd-reactor) | `VMAgent` → nodes (host firewall) | [observability](observability/README.md#network-and-pod-security) |
| TCP 10250 (kubelet) | metrics-server → nodes (host firewall) | [cluster](cluster/README.md#metrics-server) |
| TCP and UDP 514 (to the pod port 5514): syslog | Devices → Vector aggregator (`syslog.kubecluster-01.shelltopia.net`) | [observability](observability/README.md#logs) |
| TCP 6050 (Talos kernel logs), 6051 (Talos service logs), on `127.0.0.1` (IPv4 only) | Talos → the hostPorts of the Vector agent of the same node | [observability](observability/README.md#logs) |
| TCP 9100 and 8443 (`fw-01`, the web UI for the API), TCP 8729 (`sw-01`), UDP 161 (`ap-01`), TCP 3493 (`ups-01-dmz`) | Nodes (the exporters, `VMAgent`) → the scraped devices, IPv6 (`AAAA` only) | [observability](observability/README.md#external-devices) |
| TCP 80 and 443 | LAN and VPN clients → Traefik of the NAS | [nas](nas/README.md#reverse-proxy-traefik-on-its-own-address) |
| TCP 8443 (`fw-01`, the web UI for the API) | dnsweaver on the NAS → OPNsense | [nas](nas/README.md#names-appnas-01shelltopianet-by-dnsweaver) |

## Namespaces

Every namespace of `kubernetes/apps` has `kustomize.toolkit.fluxcd.io/prune: disabled`, so that a refactoring never deletes it with its content, and includes the `network-policies` component, which allows the traffic between its pods ([conventions](conventions.md#namespaces)). `kube-system` is created by Kubernetes and not managed there. [Pod Security](cluster/README.md#pod-security) is `restricted` by default: only the namespaces at a lower level carry labels.

| Namespace | Content | Pod Security | Described in |
| --- | --- | --- | --- |
| `flux-system` | flux-operator (and its web UI, `flux-operator-web`), flux-instance | `restricted` | [cluster](cluster/README.md#decisions) |
| `external-secrets` | External Secrets Operator, the `onepassword` ClusterSecretStore | `restricted` | [secrets](secrets/README.md#in-the-cluster-external-secrets) |
| `cert-manager` | cert-manager, the `ClusterIssuer`s | `restricted` | [ingress](ingress/README.md#certificate) |
| `envoy-gateway-system` | Envoy Gateway | `restricted` | [ingress](ingress/README.md#envoy-gateway) |
| `network` | The Gateways, the wildcard certificate, k8s-gateway, external-dns, cloudflare-ddns | `restricted` | [ingress](ingress/README.md), [dns](dns/README.md) |
| `piraeus-datastore` | Piraeus/LINSTOR | `privileged` | [storage](storage/README.md#decisions) |
| `tns-csi` | TNS CSI, the dynamic NFS volumes on the NAS (being tested) | `privileged` | [storage plan](storage/nfs.md#2-dynamic-nfs-volumes) |
| `backups` | VolSync, `volsync-monitor`, the groupware NFS claim and future backup jobs | `restricted` | [backups](backups/README.md), [storage](storage/README.md#decisions) |
| `media` | Media NFS claim and future media applications | `restricted` | [storage](storage/README.md#decisions) |
| `observability` | `victoria-metrics-k8s-stack` (operator, `VMSingle`, `VLSingle`, `VMAgent`, `VMAlert`, `VMAlertmanager`, kube-state-metrics), Grafana, `prometheus-operator-crds`, the Vector aggregator. Deployed by stage ([status](observability/README.md#status)) | `restricted` | [observability](observability/README.md#network-and-pod-security) |
| `observability-agents` | node-exporter (from the stack), the Vector agent | `privileged` | [observability](observability/README.md#network-and-pod-security) |
| `debug` | Throwaway test pods, `kubectl debug node` | `privileged` | [cluster](cluster/README.md#pod-security) |
| `cluster-tools` | kubelet-csr-approver, metrics-server, the VPA recommender, Goldilocks, Headlamp, Reloader, snapshot-controller | `restricted` | [cluster](cluster/README.md#pod-security) |
| `kube-system` | Cilium, CoreDNS, Intel device plugin, Spegel, the roles and bindings of the OIDC groups (`oidc`) | exempt | [cluster](cluster/README.md) |

A namespace whose applications are exposed on the internet carries the label `shelltopia.net/gateway-external: "true"` ([ingress](ingress/runbook.md#exposing-an-application)).

## Priority classes

The class of each component and the why in [cluster](cluster/README.md#resources-and-priorities). The applications have none.

| Class | Value | Defined by | Used by |
| --- | --- | --- | --- |
| `system-node-critical` | 2 000 001 000 | Kubernetes | The agents of each node: Cilium, LINSTOR satellites, CSI node plugin |
| `system-cluster-critical` | 2 000 000 000 | Kubernetes | CoreDNS, the controllers of the network and the storage |
| `infrastructure` | 1 000 000 | `kubernetes/apps/kube-system/priority-classes` | The rest of the platform, the observability and the Gateways included |

## Kubernetes access

`kubectl` logs in with the Pocket ID ([cluster](cluster/README.md#oidc-authentication)).

| What | Value | Described in |
| --- | --- | --- |
| Issuer | `https://id.shelltopia.org`, `oidc.issuer` in `talos/vars.yaml` | [cluster](cluster/README.md#oidc-authentication) |
| Client `kubelogin` | Public, PKCE, callbacks `http://localhost:8000` and `http://localhost:18000`, its id in `oidc.kubelogin_client_id` | [cluster](cluster/README.md#oidc-authentication) |
| Client `flux` | Confidential, callback `https://flux.shelltopia.org/oauth2/callback`, item `pocket-id-flux`. No audience in Talos | [cluster](cluster/README.md#flux-web-ui) |
| Client `headlamp` | Confidential, PKCE, callback `https://headlamp.shelltopia.org/oidc-callback`, item `pocket-id-headlamp`. Its id also an audience in Talos, `oidc.headlamp_client_id` | [cluster](cluster/README.md#headlamp) |
| Group `kubernetes_admins` | `oidc:kubernetes_admins`, `cluster-admin`. Also lets in Hubble UI and Goldilocks, and `GrafanaAdmin` in Grafana | [cluster](cluster/README.md#oidc-authentication) |
| Group `kubernetes_viewers` | `oidc:kubernetes_viewers`, `view` and `oidc:cluster-view` (read only). Also in the Flux web UI and Headlamp, read only, and `Viewer` in Grafana | [cluster](cluster/README.md#oidc-authentication) |
| `kubeconfig` | OIDC, `~/.config/kube/config`, `just talos kubeconfig` | [runbook](cluster/runbook.md#logging-in) |
| Admin kubeconfig | `system:masters`, `~/.config/kube/admin`, `just bootstrap kubeconfig`, deleted after use | [runbook](cluster/runbook.md#break-glass) |
| `talosconfig` | `~/.config/talos/config`, `just talos talosconfig` | [talos](../talos/README.md) |

## 1Password items

| Vault | Item | Used by | Described in |
| --- | --- | --- | --- |
| `infrastructure` | `talos-secrets` | Talos secrets bundle, the PKI of the cluster | [secrets](secrets/bootstrap.md#2-talos-secrets) |
| `infrastructure` | `docker-hub-kubecluster-01` | containerd of the nodes (rate limit) | [secrets](secrets/bootstrap.md#3-docker-hub) |
| `infrastructure` | `nas-01-nut-server` | NUT client of the nodes | [secrets](secrets/bootstrap.md#4-nut) |
| `infrastructure` | `tofu-state-encryption`, `backblaze-b2-tofu-state`, `backblaze-b2-tofu-admin`, `cloudflare-tofu` | OpenTofu | [tofu/README.md](../tofu/README.md) |
| `infrastructure` | `1password-doco-cd` | Token of Doco-CD on the NAS (field `credential`), written to the NAS by its bootstrap | [nas](nas/README.md#secrets) |
| `kubernetes` | `1password-external-secrets-operator` | Token of the store, injected by the bootstrap | [secrets](secrets/bootstrap.md#5-service-account-for-external-secrets) |
| `kubernetes` | `cloudflare-cert-manager`, `cloudflare-external-dns`, `cloudflare-ddns` | cert-manager, external-dns, cloudflare-ddns (field `credential`) | [ingress](ingress/README.md#certificate), [dns](dns/README.md#public-external-dns-and-cloudflare-ddns) |
| `kubernetes` | `restic-volsync` | VolSync | [backups](backups/README.md#destination-backblaze-b2) |
| `kubernetes` | `healthchecks` | Ping URLs of the checks, one field per check: the backups, the dead man's switch of Alertmanager (`kubecluster-01-alertmanager`) | [backups](backups/README.md#monitoring), [observability](observability/README.md#alerting) |
| `kubernetes` | `pushover-alertmanager` | Alertmanager (field `username`: the Pushover user key, `credential`: the application token) | [observability](observability/README.md#alerting) |
| `kubernetes` | `pocket-id-grafana` | Grafana, OIDC client of the Pocket ID (`username`: the client id, `credential`: the secret) | [observability](observability/README.md#grafana) |
| `kubernetes` | `pocket-id-hubble` | Hubble UI, OIDC client of the Pocket ID used by Envoy (`username`: the client id, `credential`: the secret) | [cluster](cluster/README.md#network-policies) |
| `kubernetes` | `pocket-id-goldilocks` | Goldilocks, OIDC client of the Pocket ID used by Envoy (`username`: the client id, `credential`: the secret) | [cluster](cluster/README.md#goldilocks) |
| `kubernetes` | `pocket-id-linstor-gui` | LINSTOR GUI, OIDC client of the Pocket ID used by Envoy (`username`: the client id, `credential`: the secret) | [storage](storage/bootstrap.md#6-linstor-gui) |
| `kubernetes` | `nas-01-tns-csi` | TNS CSI, TrueNAS API key (`username`: the TrueNAS user, `credential`: the key) | [storage plan](storage/nfs.md#2-dynamic-nfs-volumes) |
| `kubernetes` | `pocket-id-tns-csi` | TNS CSI dashboard, OIDC client of the Pocket ID used by Envoy (`username`: the client id, `credential`: the secret) | [storage plan](storage/nfs.md#3-monitoring-and-administration) |
| `kubernetes` | `pocket-id-flux` | Flux web UI, OIDC client of the Pocket ID used by flux-operator (`username`: the client id, `credential`: the secret) | [cluster](cluster/README.md#flux-web-ui) |
| `kubernetes` | `pocket-id-headlamp` | Headlamp, OIDC client of the Pocket ID (`username`: the client id, also in `talos/vars.yaml`; `credential`: the secret) | [cluster](cluster/README.md#headlamp) |
| `kubernetes` | `sw-01-mktxp`, `fw-01-opnsense-exporter`, `ap-01-snmp` | The exporters of the devices: MKTXP (*Login*: `username`, `password`), opnsense-exporter (`username`: the API key, `credential`: its secret), snmp-exporter (*API*, plus `privacy_key`) | [observability](observability/README.md#external-devices) |
| `kubernetes` | `backblaze-b2-cnpg` | CloudNativePG, later | [backups](backups/README.md#destination-backblaze-b2) |
| `nas` | `restic-nas` | Zerobyte on the NAS, through Doco-CD; never synced to the cluster | [backups](backups/README.md#destination-backblaze-b2), [nas](nas/README.md#secrets) |
| `nas` | `nas-01-zerobyte` | Zerobyte: `app-secret` read by Doco-CD; `username` and `password`, its local account, read by hand only | [nas](nas/README.md#backups-zerobyte) |
| `nas` | `pocket-id-zerobyte` | Zerobyte, OIDC client of the Pocket ID (`username`: the client id, `credential`: the secret), entered in its SSO settings | [nas](nas/README.md#login) |
| `nas` | `pocket-id-oauth2-proxy` | oauth2-proxy of the NAS, OIDC client of the Pocket ID (`username`: the client id, `credential`: the secret, `cookie-secret`) | [nas](nas/README.md#login) |
| `nas` | `cloudflare-traefik` | Traefik of the NAS, DNS-01 challenges (field `credential`) | [nas](nas/README.md#certificate) |
| `nas` | `fw-01-dnsweaver` | dnsweaver, API of OPNsense (`username`: the API key, `credential`: its secret) | [nas](nas/README.md#names-appnas-01shelltopianet-by-dnsweaver) |
| `personal` | Token of the workstation service account | The shell of the workstation | [secrets](secrets/README.md#on-the-workstation-a-read-only-service-account) |

The tokens to renew and their consumers are in the [secrets runbook](secrets/runbook.md#tokens-to-renew). The naming of the items is in [secrets](secrets/README.md#naming-of-the-items).

## External services

| Service | Use | Described in |
| --- | --- | --- |
| Backblaze B2 | Backups (VolSync, Zerobyte) and the OpenTofu states | [backups](backups/README.md#destination-backblaze-b2), [tofu/README.md](../tofu/README.md) |
| Cloudflare | DNS and DNSSEC of both zones, DNS-01 challenges (cluster and NAS) | [dns](dns/README.md), [ingress](ingress/README.md#certificate), [nas](nas/README.md#certificate) |
| Let's Encrypt | The wildcard certificates `*.shelltopia.org` (cluster) and `*.shelltopia.org`, `<host>.shelltopia.net` with `*.<host>.shelltopia.net` (Traefik of the Fedora CoreOS hosts) and `*.nas-01.shelltopia.net` (NAS), staging and production. ECDSA P-384 | [ingress](ingress/README.md#certificate), [traefik.toml.j2](../ansible/roles/traefik/templates/traefik.toml.j2), [nas](nas/README.md#certificate) |
| 1Password | Every secret | [secrets](secrets/README.md) |
| healthchecks.io | Checks of the backups, dead man's switch of Alertmanager | [backups](backups/README.md#monitoring), [observability](observability/README.md#alerting) |
| Pushover | Notifications of Alertmanager | [observability](observability/README.md#alerting) |
| Pocket ID (PikaPods) | OIDC login of Grafana, Hubble UI, Goldilocks, the Flux web UI, Headlamp and `kubectl`, and of Zerobyte and oauth2-proxy on the NAS; HTTP check of blackbox-exporter | [observability](observability/README.md#grafana), [cluster](cluster/README.md#oidc-authentication), [nas](nas/README.md#login), [checks](observability/README.md#external-devices) |
| Uptime Kuma (PikaPods) | External observer; HTTP check of blackbox-exporter | [observability](observability/README.md#external-devices) |
| GitHub | The repository followed by Flux and Doco-CD | [cluster](cluster/README.md#decisions), [nas](nas/README.md#containers-from-git-doco-cd) |
| Docker Hub | Pulls through the credentials of containerd | [secrets](secrets/bootstrap.md#3-docker-hub) |

## Schedules

| When | What | Described in |
| --- | --- | --- |
| Every minute | external-dns | [dns](dns/README.md#public-external-dns-and-cloudflare-ddns) |
| Every minute | The `Watchdog` alert pings healthchecks.io (grace 3 minutes), once the rules run | [observability](observability/README.md#alerting) |
| Every minute | The HTTP checks of blackbox-exporter (Pocket ID, Uptime Kuma, IPv4 and IPv6) | [observability](observability/README.md#external-devices) |
| Every 5 minutes | cloudflare-ddns detects the WAN IPv4 | [dns](dns/README.md#public-external-dns-and-cloudflare-ddns) |
| Every hour | Reconciliation of the Kustomizations and HelmReleases | [conventions](conventions.md#flux-kustomizations) |
| Every hour | Doco-CD polls the repository and deploys the stacks of the NAS | [nas](nas/README.md#containers-from-git-doco-cd) |
| Every 12 hours | Refresh of every ExternalSecret (1Password rate limits) | [secrets](secrets/README.md#rate-limits) |
| Daily, 01:30 UTC | VolSync backups, by default | [backups](backups/README.md) |
| Daily, 09:00 | `volsync-monitor`, then the ping of its healthchecks check | [backups](backups/README.md#monitoring) |
| Every 7 days | VolSync prune | [backups](backups/README.md) |
| Every 30 days | Rotation of the workstation token | [secrets](secrets/runbook.md#rotating-the-workstation-token) |
