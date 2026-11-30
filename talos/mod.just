set default-list
set default-script
set lazy
set quiet
set script-interpreter := ['bash', '-euo', 'pipefail']
set shell := ['bash', '-euo', 'pipefail', '-c']

# Out of the repository: the agents of the dev container cannot read them (.devcontainer/).
export TALOSCONFIG := config_directory() / "talos" / "config"
kubeconfig := config_directory() / "kube" / "config"

just := quote(just_executable()) + " --justfile " + quote(justfile())
vars := source_directory() / "vars.yaml"

# 1Password location of the Talos secrets bundle (cluster PKI, tokens...).
# Keep it out of the vault readable by External Secrets.
op_vault := "infrastructure"
op_item := "talos-secrets"

# The personal account, through the desktop app on the host: `op` in the toolbox uses the
# workstation service account, which is read-only (docs/secrets/README.md).
op_personal := "host-spawn op"

[doc('Generate the cluster secrets bundle and store it in 1Password (one-time operation)')]
gen-secrets:
    {{ op_personal }} vault get '{{ op_vault }}' >/dev/null
    if {{ op_personal }} document get '{{ op_item }}' --vault '{{ op_vault }}' >/dev/null 2>&1; then
        echo "op://{{ op_vault }}/{{ op_item }} already exists, refusing to overwrite it." >&2
        exit 1
    fi
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    talosctl gen secrets --output-file "$tmp/secrets.yaml"
    # Read by the host process: /tmp is shared between the host and the toolbox.
    {{ op_personal }} document create "$tmp/secrets.yaml" --title '{{ op_item }}' --vault '{{ op_vault }}' --file-name secrets.yaml >/dev/null
    echo "Secrets bundle stored in op://{{ op_vault }}/{{ op_item }}"

[doc('Get the Image Factory schematic ID of schematic.yaml')]
schematic-id:
    curl --fail --silent --show-error --request POST --data-binary '@{{ source_directory() }}/schematic.yaml' https://factory.talos.dev/schematics | jq --raw-output '.id'

# Layers and patch order: see README.md.
[doc('Render the machine config of a node to stdout')]
render-config node:
    {{ just }} talos node-fqdn '{{ node }}' >/dev/null
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    mkdir "$tmp/patches"
    op document get '{{ op_item }}' --vault '{{ op_vault }}' > "$tmp/secrets.yaml"
    patches=(--config-patch '@{{ source_directory() }}/patches/controlplane-reset.yaml')
    for file in '{{ source_directory() }}'/patches/*.yaml; do
        [[ "$file" == */controlplane-reset.yaml ]] || patches+=(--config-patch "@$file")
    done
    for file in '{{ source_directory() }}'/patches/*.yaml.j2; do
        name="$(basename "$file" .j2)"
        {{ just }} template "$file" -D 'node={{ node }}' > "$tmp/patches/$name"
        patches+=(--config-patch "@$tmp/patches/$name")
    done
    patches+=(--config-patch '@{{ source_directory() }}/nodes/{{ node }}.yaml')
    image="$({{ just }} talos installer-image)"
    {{ just }} talos gen-config "$tmp/secrets.yaml" \
        --output-types controlplane \
        --install-image "$image" \
        --with-docs=false \
        --with-examples=false \
        "${patches[@]}" \
        --output -

[doc('Apply the machine config to a node, e.g. `just talos apply-node kube-01 --insecure` (maintenance mode) or `--dry-run`')]
[confirm('Apply the machine config to ' + node + '? [y/N]')]
apply-node node *args:
    fqdn="$({{ just }} talos node-fqdn '{{ node }}')"
    config="$({{ just }} talos render-config '{{ node }}')"
    talosctl --nodes "$fqdn" apply-config --file /dev/stdin {{ args }} <<< "$config"

# `--yes` only skips the confirmation of apply-node: nothing is applied with `--dry-run`.
[doc('Show the diff between the rendered and the running machine config of every node')]
diff:
    mapfile -t nodes < <(yq -r '.nodes[]' '{{ vars }}')
    for node in "${nodes[@]}"; do
        {{ just }} log info "Comparing with the running config..." node "$node"
        {{ just }} --yes talos apply-node "$node" --dry-run
    done

[doc('Generate the talosconfig client file (~/.config/talos/config)')]
talosconfig:
    secrets="$(mktemp)"
    trap 'rm -f "$secrets"' EXIT
    mkdir -p "$(dirname "$TALOSCONFIG")"
    op document get '{{ op_item }}' --vault '{{ op_vault }}' > "$secrets"
    {{ just }} talos gen-config "$secrets" --output-types talosconfig --output "$TALOSCONFIG" --force
    mapfile -t fqdns < <({{ just }} talos node-fqdns)
    talosctl config endpoint "${fqdns[@]}"
    talosctl config node "${fqdns[0]}"
    echo "talosconfig written to $TALOSCONFIG"

# No call to the cluster: the endpoint of vars.yaml, the CA of the cluster from the secrets bundle,
# and kubelogin as the exec plugin: the browser at the first call, then its token cache
# (~/.kube/cache/oidc-login). `Never`: kubelogin reads no stdin with the browser login, and
# kubectl keeps its own (`kubectl apply -f -`). The admin kubeconfig, for the break-glass and the
# bootstrap: `just bootstrap kubeconfig` (docs/cluster/runbook.md#break-glass).
[doc('Generate the OIDC kubeconfig (~/.config/kube/config)')]
kubeconfig:
    name="$(yq -r '.cluster.name' '{{ vars }}')"
    endpoint="$(yq -r '.cluster.endpoint' '{{ vars }}')"
    issuer="$(yq -r '.oidc.issuer' '{{ vars }}')"
    client_id="$(yq -r '.oidc.kubelogin_client_id' '{{ vars }}')"
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    op document get '{{ op_item }}' --vault '{{ op_vault }}' | yq -r '.certs.k8s.crt' | base64 -d > "$tmp/ca.crt"
    export KUBECONFIG="$tmp/kubeconfig"
    kubectl config set-cluster "$name" --server="$endpoint" --certificate-authority="$tmp/ca.crt" --embed-certs >/dev/null
    kubectl config set-credentials oidc \
        --exec-api-version=client.authentication.k8s.io/v1 \
        --exec-interactive-mode=Never \
        --exec-command=kubelogin \
        --exec-arg=get-token \
        --exec-arg="--oidc-issuer-url=$issuer" \
        --exec-arg="--oidc-client-id=$client_id" \
        --exec-arg=--oidc-extra-scope=profile \
        --exec-arg=--oidc-extra-scope=groups \
        --exec-arg=--oidc-extra-scope=offline_access >/dev/null
    kubectl config set-context "$name" --cluster="$name" --user=oidc >/dev/null
    kubectl config use-context "$name" >/dev/null
    mkdir -p "$(dirname '{{ kubeconfig }}')"
    mv "$tmp/kubeconfig" '{{ kubeconfig }}'
    echo "kubeconfig written to {{ kubeconfig }}"

[doc('Upgrade Talos on a node to the version and schematic of the repository')]
[confirm('Upgrade Talos on ' + node + '? [y/N]')]
upgrade-node node *args:
    fqdn="$({{ just }} talos node-fqdn '{{ node }}')"
    image="$({{ just }} talos installer-image)"
    talosctl --nodes "$fqdn" upgrade --image "$image" {{ args }}

[doc('Upgrade Kubernetes to the version of the repository, e.g. `just talos upgrade-k8s --dry-run`')]
upgrade-k8s *args:
    mapfile -t fqdns < <({{ just }} talos node-fqdns)
    version="$(yq -r '.kubernetes_version' '{{ vars }}')"
    talosctl --nodes "${fqdns[0]}" upgrade-k8s --to "${version#v}" --with-docs=false --with-examples=false {{ args }}

[doc('Reboot a node')]
[confirm('Reboot ' + node + '? [y/N]')]
reboot-node node:
    talosctl --nodes "$({{ just }} talos node-fqdn '{{ node }}')" reboot

[doc('Shut a node down after cordoning and draining it, `--force` skips both')]
[confirm('Shut ' + node + ' down? [y/N]')]
shutdown-node node *args:
    talosctl --nodes "$({{ just }} talos node-fqdn '{{ node }}')" shutdown {{ args }}

[doc('Reset a node: it leaves the cluster, wipes its data and reboots in maintenance mode')]
[confirm('Reset ' + node + '? ALL ITS DATA WILL BE LOST. [y/N]')]
reset-node node:
    # r-storage (NVMe raw volume) is locked to STATE: it would be unreadable after the reset anyway.
    talosctl --nodes "$({{ just }} talos node-fqdn '{{ node }}')" reset --graceful --reboot --system-labels-to-wipe STATE --system-labels-to-wipe EPHEMERAL --system-labels-to-wipe r-storage

# The schematic prefix in the file name tells ISOs of the same version apart.
[doc('Download the Secure Boot Talos ISO matching schematic.yaml and the Talos version')]
download-image:
    schematic="$({{ just }} talos schematic-id)"
    version="$(yq -r '.talos_version' '{{ vars }}')"
    curl --fail --location --progress-bar \
        --retry 5 --retry-delay 5 --retry-all-errors --remove-on-error \
        --output '{{ source_directory() }}/talos-'"$version-${schematic:0:8}"'-amd64-secureboot.iso' \
        "https://factory.talos.dev/image/$schematic/$version/metal-amd64-secureboot.iso"

# FQDN of a node of vars.yaml (`<node>.<domain>`), the name used to reach it.
[private]
node-fqdn node:
    yq -e -r '.domain as $domain | .nodes[] | select(. == "{{ node }}") | . + "." + $domain' '{{ vars }}' || { echo "Unknown node '{{ node }}', see {{ vars }}" >&2; exit 1; }

# FQDNs of all the nodes of vars.yaml, in order.
[private]
node-fqdns:
    yq -r '.domain as $domain | .nodes[] | . + "." + $domain' '{{ vars }}'

[private]
installer-image:
    schematic="$({{ just }} talos schematic-id)"
    version="$(yq -r '.talos_version' '{{ vars }}')"
    echo "factory.talos.dev/metal-installer-secureboot/$schematic:$version"

# Wrapper around `talosctl gen config` feeding the secrets bundle (a file already fetched from
# 1Password by the caller) and the versions.
[private]
gen-config secrets *args:
    name="$(yq -r '.cluster.name' '{{ vars }}')"
    endpoint="$(yq -r '.cluster.endpoint' '{{ vars }}')"
    talos_version="$(yq -r '.talos_version' '{{ vars }}')"
    kubernetes_version="$(yq -r '.kubernetes_version' '{{ vars }}')"
    talosctl gen config "$name" "$endpoint" \
        --with-secrets '{{ secrets }}' \
        --talos-version "$talos_version" \
        --kubernetes-version "$kubernetes_version" \
        {{ args }}
