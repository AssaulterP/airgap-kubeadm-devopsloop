#!/usr/bin/env bash
# Step 5. Cluster add-ons for HCL DevOps Loop, single node or multi-node.
# Run this on the control plane after 3-init-k8s.sh:
#   sudo ./5-prepare-loop.sh
#
# Installs metrics-server, cert-manager, and Emissary from
# complete-kubeadm-package/emissary. Istio, Gateway API, and Longhorn
# are not installed. The NFS provisioner image is loaded. The chart
# is installed only when NFS_SERVER is set.
#
# Add-on pods use the in-cluster API (10.96.0.1:443). A pod cannot dial
# the load-balancer address. kube-proxy mode is nftables. An empty mode
# is iptables, and on this RHEL that resets connections from the node
# to pod IPs.
#
set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

find_helm_archive() {
    local name="$1" script_dir cand
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    for cand in \
        "${script_dir}/../complete-kubeadm-package/${name}" \
        "${script_dir}/${name}" \
        "${script_dir}/complete-kubeadm-package/${name}"
    do
        if [[ -f "$cand" ]]; then
            readlink -f "$cand"
            return 0
        fi
    done
    return 1
}

install_helm_archive() {
    local archive="$1" dest="$2" tmp bin
    tmp="$(mktemp -d)"
    tar -xzf "$archive" -C "$tmp"
    bin="$(find "$tmp" -type f -name helm -print -quit)"
    if [[ -z "$bin" ]]; then
        rm -rf "$tmp"
        printf '[ERROR] helm binary not found inside %s\n' "$archive" >&2
        return 1
    fi
    install -m 0755 "$bin" "$dest"
    if command -v restorecon >/dev/null 2>&1; then
        restorecon "$dest" >/dev/null 2>&1 || true
    fi
    rm -rf "$tmp"
    hash -r
}

ensure_helm4() {
    local have archive
    if [[ -x /usr/local/bin/helm ]]; then
        have="$(/usr/local/bin/helm version --template '{{.Version}}' 2>/dev/null || true)"
        if [[ "$have" == v4.3.* ]]; then
            printf '[OK]   helm %s\n' "$have"
            return 0
        fi
    fi
    archive="$(find_helm_archive helm-v4.3.1-linux-amd64.tar.gz)" || {
        printf '[ERROR] helm 4.3.1 archive not found (helm-v4.3.1-linux-amd64.tar.gz)\n' >&2
        return 1
    }
    printf '[OK]   Installing Helm 4.3.1 from %s\n' "$archive"
    install_helm_archive "$archive" /usr/local/bin/helm
    /usr/local/bin/helm version --template 'Helm {{.Version}}{{"\n"}}'
}

ensure_helm3() {
    local have archive
    if [[ -x /usr/local/bin/helm ]]; then
        have="$(/usr/local/bin/helm version --template '{{.Version}}' 2>/dev/null || true)"
        if [[ "$have" == v3.7.* ]]; then
            printf '[OK]   helm %s\n' "$have"
            return 0
        fi
    fi
    archive="$(find_helm_archive helm-v3.7.2-linux-amd64.tar.gz)" || {
        printf '[ERROR] helm 3.7.2 archive not found (helm-v3.7.2-linux-amd64.tar.gz)\n' >&2
        return 1
    }
    printf '[OK]   Installing Helm 3.7.2 from %s\n' "$archive"
    install_helm_archive "$archive" /usr/local/bin/helm
    /usr/local/bin/helm version --template 'Helm {{.Version}}{{"\n"}}'
}

if [[ "${1:-}" == "--emissary" ]]; then
# Install Emissary the way complete-kubeadm-package/emissary does.
# CRDs and apiext use emissary 3.9.1. The ingress Deployment uses
# emissary 3.12.2, release name emissary-ingress, and the kubectl 1.5.10
# init container. The Service is given the DevOps Loop ports and an
# externalIP. EMISSARY_DOMAIN defaults to <ip>.nip.io and can be any other
# name. CoreDNS rewrites that name to the Emissary Service. The Loop
# installer DOMAIN must be the same name.
#
#   sudo ./5-prepare-loop.sh --emissary
#   sudo EMISSARY_DOMAIN=loop.example.com ./5-prepare-loop.sh --emissary
#
# EMISSARY_EXTERNAL_IP   address published on the Service
#                        (default: load-balancer IP, else worker IPs)
# EMISSARY_DOMAIN        name Loop pods call (default: ${EMISSARY_EXTERNAL_IP}.nip.io)
# EMISSARY_DIR           chart and manifest directory
# Images are the names already stored in the offline tarballs:
#   docker.io/library/emissary:3.9.1
#   docker.io/library/emissary:3.12.2
#   docker.io/library/kubectl:1.5.10

set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EMISSARY_DIR="${EMISSARY_DIR:-${SCRIPT_DIR}/../complete-kubeadm-package/emissary}"
EMISSARY_IMAGE_39="docker.io/library/emissary:3.9.1"
EMISSARY_IMAGE_312="docker.io/library/emissary:3.12.2"
KUBECTL_IMAGE="docker.io/library/kubectl:1.5.10"

log()  { printf '\n[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
ok()   { printf '[OK]   %s\n' "$*"; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

command -v kubectl >/dev/null 2>&1 || die "kubectl is required"
HELM_BEFORE="$(/usr/local/bin/helm version --template '{{.Version}}' 2>/dev/null || true)"
ensure_helm3 || die "Helm 3.7.2 is required"
restore_helm_after_emissary() {
    if [[ "${HELM_BEFORE:-}" == v4.* ]]; then
        ensure_helm4 || true
    fi
}
trap restore_helm_after_emissary EXIT
command -v python3 >/dev/null 2>&1 || die "python3 is required"
kubectl get nodes >/dev/null 2>&1 || die "kubectl cannot reach the cluster"

[[ -d "$EMISSARY_DIR" ]] || die "Emissary directory not found: $EMISSARY_DIR"
[[ -f "${EMISSARY_DIR}/emissary-crds-3.9.1.yaml" ]] || die "Missing ${EMISSARY_DIR}/emissary-crds-3.9.1.yaml"
[[ -f "${EMISSARY_DIR}/emissary-ingress/Chart.yaml" ]] || die "Missing Emissary chart under ${EMISSARY_DIR}/emissary-ingress"
[[ -f "${EMISSARY_DIR}/emissary-ingress-service-ssh-patch.yaml" ]] || die "Missing emissary-ingress-service-ssh-patch.yaml"

tag_image() {
    local src="$1" dst="$2"
    if ctr -n k8s.io images ls -q | grep -Fxq "$dst"; then
        ok "containerd already has ${dst}"
        return 0
    fi
    if ctr -n k8s.io images ls -q | grep -Fxq "$src"; then
        ctr -n k8s.io images tag "$src" "$dst"
        ok "tagged ${src} -> ${dst}"
        return 0
    fi
    return 1
}

import_tar() {
    local tar="$1"
    [[ -f "$tar" ]] || return 0
    log "Importing ${tar}"
    ctr -n k8s.io images import "$tar" \
        || ctr -n k8s.io images import --all-platforms "$tar" \
        || die "Failed to import $tar"
}

if command -v ctr >/dev/null 2>&1; then
    import_tar "${EMISSARY_DIR}/emissary-crds_3.9.1.tar"
    import_tar "${EMISSARY_DIR}/emissary-ingressemissary3.12.2.tar"
    import_tar "${EMISSARY_DIR}/kubectl-1-5-10.tar"
    ctr -n k8s.io images ls -q | grep -Fxq "$EMISSARY_IMAGE_39" \
        || die "containerd has no ${EMISSARY_IMAGE_39}. Import ${EMISSARY_DIR}/emissary-crds_3.9.1.tar on every node."
    ctr -n k8s.io images ls -q | grep -Fxq "$EMISSARY_IMAGE_312" \
        || die "containerd has no ${EMISSARY_IMAGE_312}. Import ${EMISSARY_DIR}/emissary-ingressemissary3.12.2.tar on every node."
    tag_image "registry.devopsloop.in:443/loopimages/kubectl:1.5.10" "$KUBECTL_IMAGE" \
        || die "containerd has no ${KUBECTL_IMAGE}. Import ${EMISSARY_DIR}/kubectl-1-5-10.tar on every node."
    ok "Emissary images are in containerd"
else
    log "ctr is not on this host. Images must already be in containerd on every node."
fi

log "Create emissary namespaces"
kubectl create namespace emissary --dry-run=client -o yaml | kubectl apply -f -
kubectl create namespace emissary-system --dry-run=client -o yaml | kubectl apply -f -
ok "namespaces emissary and emissary-system are present"

log "Apply Emissary 3.9.1 CRDs"
kubectl apply -f "${EMISSARY_DIR}/emissary-crds-3.9.1.yaml"
kubectl -n emissary-system patch deploy emissary-apiext --type strategic --patch "$(cat <<'EOF'
spec:
  template:
    spec:
      tolerations:
        - key: node-role.kubernetes.io/control-plane
          operator: Exists
          effect: NoSchedule
EOF
)"
kubectl -n emissary-system rollout status deploy/emissary-apiext --timeout=180s \
    || die "emissary-apiext did not become available"
ok "emissary-apiext is available"

log "Helm install emissary-ingress ${EMISSARY_DIR}/emissary-ingress"
# A previous on-prem manifest created this Deployment without a Helm release.
# Helm cannot adopt it, so remove only that Deployment and Service first.
if ! helm status emissary-ingress --namespace emissary >/dev/null 2>&1; then
    kubectl -n emissary delete deploy emissary-ingress --ignore-not-found
    kubectl -n emissary delete svc emissary-ingress emissary-ingress-admin --ignore-not-found
fi
TOL_FILE="$(mktemp)"
cat > "$TOL_FILE" <<'EOF'
tolerations:
  - key: node-role.kubernetes.io/control-plane
    operator: Exists
    effect: NoSchedule
EOF
helm upgrade --install emissary-ingress "${EMISSARY_DIR}/emissary-ingress" \
    --namespace emissary \
    --create-namespace \
    -f "$TOL_FILE"
rm -f "$TOL_FILE"
kubectl -n emissary wait --for=condition=available --timeout=300s \
    deploy -l app.kubernetes.io/instance=emissary-ingress \
    || die "emissary-ingress did not become available"
ok "emissary-ingress is available"

# The load-balancer address is the ingress address. It stays up when a
# worker or a control plane is down, and Loop has one INGRESS_IP.
# Worker addresses are used only when that endpoint is itself a control-plane
# node, which means there is no separate load balancer. A single-node
# cluster has no worker, so that node's address is used.
# EMISSARY_EXTERNAL_IP overrides the choice.
if [[ -n "${EMISSARY_EXTERNAL_IP:-}" ]]; then
    EMISSARY_EXTERNAL_IPS=("$EMISSARY_EXTERNAL_IP")
    EMISSARY_IP_SOURCE="override"
else
    mapfile -t _emissary_ip_lines < <(python3 - <<'PY'
import json, subprocess
def kubectl(*args):
    return subprocess.check_output(["kubectl", *args], text=True)
nodes = json.loads(kubectl("get", "nodes", "-o", "json"))["items"]
masters = set()
workers = []
for node in nodes:
    labels = node["metadata"].get("labels", {})
    ip = ""
    for address in node["status"].get("addresses", []):
        if address.get("type") == "InternalIP" and address.get("address"):
            ip = address["address"]
            break
    if not ip:
        continue
    if "node-role.kubernetes.io/control-plane" in labels or "node-role.kubernetes.io/master" in labels:
        masters.add(ip)
    else:
        workers.append(ip)
endpoint = ""
try:
    cfg = kubectl("-n", "kube-system", "get", "cm", "kubeadm-config", "-o", "jsonpath={.data.ClusterConfiguration}")
except subprocess.CalledProcessError:
    cfg = ""
for line in cfg.splitlines():
    if line.startswith("controlPlaneEndpoint:"):
        endpoint = line.split(":", 1)[1].strip()
        if endpoint.count(":") == 1:
            endpoint = endpoint.split(":", 1)[0]
        break
if endpoint and endpoint not in masters:
    print("source lb")
    print(endpoint)
elif workers:
    print("source worker")
    for ip in workers:
        print(ip)
elif endpoint:
    print("source node")
    print(endpoint)
elif masters:
    print("source node")
    print(sorted(masters)[0])
PY
)
    EMISSARY_IP_SOURCE="${_emissary_ip_lines[0]#source }"
    EMISSARY_EXTERNAL_IPS=("${_emissary_ip_lines[@]:1}")
    unset _emissary_ip_lines
fi
[[ "${#EMISSARY_EXTERNAL_IPS[@]}" -gt 0 && -n "${EMISSARY_EXTERNAL_IPS[0]}" ]] || die "Could not determine EMISSARY_EXTERNAL_IP"
EMISSARY_EXTERNAL_IP="${EMISSARY_EXTERNAL_IPS[0]}"
EMISSARY_DOMAIN="${EMISSARY_DOMAIN:-${EMISSARY_EXTERNAL_IP}.nip.io}"
case "$EMISSARY_IP_SOURCE" in
    lb)
        log "Emissary externalIP is the load balancer ${EMISSARY_EXTERNAL_IP}. Forward 80, 443, 7919, 7920, and 9022 on that address to the nodes."
        ;;
    worker)
        log "No separate load balancer. Emissary externalIPs are the worker addresses: ${EMISSARY_EXTERNAL_IPS[*]}. INGRESS_IP is ${EMISSARY_EXTERNAL_IP}."
        ;;
    node)
        log "Single node. Emissary externalIP is ${EMISSARY_EXTERNAL_IP}."
        ;;
    override)
        log "Emissary externalIP is ${EMISSARY_EXTERNAL_IP} from EMISSARY_EXTERNAL_IP."
        ;;
esac

log "Publish Service emissary-ingress on ${EMISSARY_EXTERNAL_IPS[*]} for ${EMISSARY_DOMAIN}"
EMISSARY_EXTERNAL_JSON="$(printf '%s\n' "${EMISSARY_EXTERNAL_IPS[@]}" | python3 -c 'import json,sys; print(json.dumps([line.strip() for line in sys.stdin if line.strip()]))')"
kubectl patch service emissary-ingress -n emissary --type merge \
    -p "{\"spec\":{\"externalIPs\":${EMISSARY_EXTERNAL_JSON}}}"
kubectl patch service emissary-ingress -n emissary \
    --patch-file "${EMISSARY_DIR}/emissary-ingress-service-ssh-patch.yaml"
ok "Service emissary-ingress externalIP=${EMISSARY_EXTERNAL_IPS[*]}"
kubectl -n emissary get svc emissary-ingress -o wide

log "Point ${EMISSARY_DOMAIN} at the Emissary Service from inside the cluster"
python3 - "$EMISSARY_DOMAIN" <<'PY'
import json, re, subprocess, sys
domain = sys.argv[1]
escaped = re.escape(domain)
raw = subprocess.check_output(["kubectl", "-n", "kube-system", "get", "cm", "coredns", "-o", "json"])
cm = json.loads(raw)
core = cm["data"]["Corefile"]
marker = "# devops-loop-emissary"
rules = (
    "    " + marker + "\n"
    "    rewrite name exact " + domain + " emissary-ingress.emissary.svc.cluster.local\n"
    "    rewrite name regex .*\\." + escaped + "\\.? emissary-ingress.emissary.svc.cluster.local\n"
)
block = re.compile(
    r"    # devops-loop-emissary\n"
    r"    rewrite name exact \S+ emissary-ingress\.emissary\.svc\.cluster\.local\n"
    r"    rewrite name regex \S+ emissary-ingress\.emissary\.svc\.cluster\.local\n"
)
if block.search(core):
    new_core = block.sub(rules, core, count=1)
elif marker not in core:
    needle = ".:53 {"
    if needle not in core:
        sys.exit("CoreDNS Corefile has no .:53 server block")
    new_core = core.replace(needle, needle + "\n" + rules, 1)
else:
    sys.exit("CoreDNS has a devops-loop-emissary marker in an unexpected form")
if new_core == core:
    print("coredns already sends " + domain + " to emissary")
    sys.exit(0)
cm["data"]["Corefile"] = new_core
cm.pop("status", None)
meta = cm.setdefault("metadata", {})
meta.pop("managedFields", None)
meta.pop("resourceVersion", None)
proc = subprocess.run(["kubectl", "apply", "-f", "-"], input=json.dumps(cm).encode(), check=False)
if proc.returncode != 0:
    sys.exit(proc.returncode)
print("coredns updated")
PY
kubectl -n kube-system rollout restart deploy/coredns
kubectl -n kube-system rollout status deploy/coredns --timeout=120s
ok "CoreDNS sends ${EMISSARY_DOMAIN} to emissary-ingress.emissary.svc.cluster.local"

printf '\nEmissary is ready for HCL DevOps Loop.\n'
printf 'Set INGRESS_IP=%s and DOMAIN=%s in HCL-loop-K8s-install.sh\n' \
    "$EMISSARY_EXTERNAL_IP" "$EMISSARY_DOMAIN"
exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="${LOOP_PREPARE_LOG:-/tmp/loop-prepare.$(hostname -s).log}"
STEP=0
FAIL=0

exec > >(tee -a "$LOG_FILE") 2>&1
# tee runs in the background. Close its pipe and wait on exit so the last
# lines are printed instead of being dropped when this script ends.
finish_log() {
    exec >&- 2>&-
    wait || true
}
trap finish_log EXIT

log()  { printf '\n[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
ok()   { printf '[OK]   %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
err()  { printf '[ERROR] %s\n' "$*"; FAIL=1; }
die()  { err "$*"; err "Log: $LOG_FILE"; exit 1; }
step() { STEP=$((STEP + 1)); printf '\n========== STEP %02d: %s ==========\n' "$STEP" "$*"; }

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing command: $1"; }

wait_rollout() {
    local ns="$1" kind="$2" name="$3" timeout="${4:-180s}"
    kubectl -n "$ns" rollout status "$kind/$name" --timeout="$timeout"
}

wait_deploy_ready() {
    local ns="$1" name="$2" timeout="${3:-180s}"
    wait_rollout "$ns" deploy "$name" "$timeout"
    kubectl wait --for=condition=available "deploy/${name}" -n "$ns" --timeout="$timeout"
}

wait_endpoints() {
    local ns="$1" svc="$2" timeout_s="${3:-120}"
    local i=0
    while (( i < timeout_s )); do
        local ready
        ready="$(kubectl -n "$ns" get endpoints "$svc" -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null || true)"
        if [[ -n "$ready" ]]; then
            ok "Service ${ns}/${svc} has ready endpoints"
            return 0
        fi
        sleep 2
        i=$((i + 2))
    done
    return 1
}

# apiext fills service, path, and caBundle. This only waits.
wait_emissary_apiext_configured() {
    local timeout_s="${1:-180}"
    local i=0
    while (( i < timeout_s )); do
        local name ns port path ca
        name="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.name}' 2>/dev/null || true)"
        ns="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.namespace}' 2>/dev/null || true)"
        port="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.port}' 2>/dev/null || true)"
        path="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.path}' 2>/dev/null || true)"
        ca="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.caBundle}' 2>/dev/null || true)"
        if [[ "$name" == "emissary-apiext" && "$ns" == "emissary-system" \
            && "$port" == "443" && "$path" == "/webhooks/crd-convert" && -n "$ca" ]]; then
            ok "emissary-apiext injected the conversion webhook (caBundle length=${#ca})"
            return 0
        fi
        if (( i % 30 == 0 )); then
            local url
            url="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.url}' 2>/dev/null || true)"
            warn "waiting for apiext to inject the webhook (${i}s): ${ns}/${name}:${port}${path} url=${url:-<none>} caBundle=${#ca}"
        fi
        sleep 5
        i=$((i + 5))
    done
    err "emissary-apiext did not inject service :443 path /webhooks/crd-convert"
    kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig}' 2>/dev/null || true
    printf '\n'
    return 1
}

wait_emissary_module_ready() {
    local timeout_s="${1:-180}"
    local i=0
    local tmp="/tmp/emissary-module-probe.yaml"
    local errf="/tmp/emissary-module-probe.err"
    kubectl create namespace emissary --dry-run=client -o yaml | kubectl apply -f - >/dev/null

    for api in getambassador.io/v2 getambassador.io/v3alpha1; do
        i=0
        cat >"$tmp" <<EOF
apiVersion: ${api}
kind: Module
metadata:
  name: emissary-webhook-probe
  namespace: emissary
spec:
  config: {}
EOF
        while (( i < timeout_s )); do
            if kubectl apply --dry-run=server --request-timeout=8s -f "$tmp" >/dev/null 2>"$errf"; then
                ok "Module probe OK for ${api}"
                break
            fi
            if (( i % 30 == 0 )); then
                warn "Module probe (${api}) failing (${i}s): $(tr '\n' ' ' <"$errf" | head -c 180)"
            fi
            sleep 5
            i=$((i + 5))
        done
        if (( i >= timeout_s )); then
            err "Module probe failed for ${api}: $(cat "$errf" 2>/dev/null || true)"
            rm -f "$tmp" "$errf"
            return 1
        fi
    done
    rm -f "$tmp" "$errf"
    return 0
}

apply_with_retry() {
    local file="$1" attempts="${2:-24}" sleep_s="${3:-5}"
    local n=1
    local out=""
    while (( n <= attempts )); do
        if out="$(kubectl apply -f "$file" 2>&1)"; then
            printf '%s\n' "$out"
            return 0
        fi
        printf '%s\n' "$out"
        if ! printf '%s' "$out" | grep -qiE 'conversion webhook|connection refused|timeout|no endpoints|dial tcp|resourceVersion'; then
            return 1
        fi
        warn "Apply failed; retry ${n}/${attempts} in ${sleep_s}s"
        sleep "$sleep_s"
        n=$((n + 1))
    done
    return 1
}

# Drop a previous KUBERNETES_SERVICE_HOST=<LB> override. Pods then use
# the kubernetes Service. A trailing '-' on the env name deletes it.
clear_api_env() {
    local ns="$1" kind="$2" name="$3"
    kubectl -n "$ns" set env "$kind/$name" \
        KUBERNETES_SERVICE_HOST- \
        KUBERNETES_SERVICE_PORT- \
        KUBERNETES_SERVICE_PORT_HTTPS- \
        >/dev/null
    ok "In-cluster API left at the kubernetes Service on ${ns}/${kind}/${name}"
}

# RHEL 10: kube-proxy with mode "" programs iptables. Pod probes then
# die with "connection reset by peer". nftables is the mode that worked.
ensure_kube_proxy_nftables() {
    local mode=""
    if ! kubectl -n kube-system get cm kube-proxy >/dev/null 2>&1; then
        warn "kube-proxy ConfigMap not found; leaving proxy mode unchanged"
        return 0
    fi
    mode="$(kubectl -n kube-system get cm kube-proxy -o go-template='{{index .data "config.conf"}}' \
        | awk '/^mode:/{gsub(/"/,"",$2); print $2; exit}')"
    if [[ "$mode" == "nftables" ]]; then
        ok "kube-proxy mode is already nftables"
        return 0
    fi
    echo "Setting kube-proxy mode=nftables (was ${mode:-empty})"
    kubectl -n kube-system get cm kube-proxy -o yaml \
      | sed -e 's/mode: ""/mode: "nftables"/' \
            -e 's/mode: "iptables"/mode: "nftables"/' \
            -e 's/mode: iptables/mode: "nftables"/' \
      | kubectl apply -f - || die "Could not set kube-proxy mode=nftables"
    kubectl -n kube-system rollout restart ds/kube-proxy
    kubectl -n kube-system rollout status ds/kube-proxy --timeout=180s \
      || die "kube-proxy did not become ready after the nftables switch"
    ok "kube-proxy is nftables"
}

dump_ns() {
    local ns="$1"
    warn "Diagnostics for namespace ${ns}:"
    kubectl -n "$ns" get pod -o wide || true
    kubectl -n "$ns" get deploy,svc -o wide || true
    kubectl -n "$ns" describe pods 2>/dev/null | tail -n 80 || true
    kubectl -n "$ns" logs --all-containers --tail=80 -l app.kubernetes.io/name=emissary-apiext 2>/dev/null || true
    kubectl -n "$ns" logs --all-containers --tail=80 -l app.kubernetes.io/name=emissary-ingress 2>/dev/null || true
}

# A second apply of the CRD documents blanks caBundle. Re-apply everything else.
apply_emissary_non_crd() {
    local src="$1"
    python3 - "$src" <<'PY' | kubectl apply -f -
import sys
chunks = open(sys.argv[1], encoding="utf-8").read().split("---\n")
for c in chunks:
    if "kind: CustomResourceDefinition" in c:
        continue
    if c.strip():
        print("---")
        print(c, end="" if c.endswith("\n") else "\n")
PY
}

# A previous loop-prepare deleted Longhorn and left the namespace Terminating
# after its CRDs were already gone. Finish that namespace. A running Longhorn
# is left alone; this script does not uninstall it.
finish_terminating_longhorn() {
    local phase
    phase="$(kubectl get ns longhorn-system -o jsonpath='{.status.phase}' 2>/dev/null || true)"
    [[ "$phase" == "Terminating" ]] || return 0
    log "longhorn-system is already Terminating from the previous delete. Finishing it."
    while IFS= read -r res; do
        [[ -n "$res" ]] || continue
        kubectl get -n longhorn-system "$res" -o name 2>/dev/null | while IFS= read -r obj; do
            [[ -n "$obj" ]] || continue
            kubectl patch -n longhorn-system "$obj" --type=merge -p '{"metadata":{"finalizers":[]}}' >/dev/null 2>&1 || true
            kubectl delete -n longhorn-system "$obj" --force --grace-period=0 --wait=false >/dev/null 2>&1 || true
        done
    done < <(kubectl api-resources --verbs=list --namespaced -o name 2>/dev/null || true)
    kubectl get ns longhorn-system -o json \
        | python3 -c 'import json,sys; ns=json.load(sys.stdin); ns.setdefault("spec",{})["finalizers"]=[]; json.dump(ns, sys.stdout)' \
        | kubectl replace --raw /api/v1/namespaces/longhorn-system/finalize -f - >/dev/null 2>&1 || true
    local i
    for i in $(seq 1 30); do
        kubectl get ns longhorn-system >/dev/null 2>&1 || return 0
        sleep 2
    done
    return 1
}

if [[ "${EUID}" -ne 0 ]]; then
    die "Run as root: sudo ./5-prepare-loop.sh"
fi

PKG_ROOT=""
OWNER="${SUDO_USER:-${USER:-$(id -un 2>/dev/null || echo root)}}"
CANDIDATE_ROOTS=(
    "${SCRIPT_DIR}/complete-kubeadm-package"
    "${SCRIPT_DIR}/../complete-kubeadm-package"
    "${SCRIPT_DIR}"
    "${PWD}/complete-kubeadm-package"
    "${PWD}/../complete-kubeadm-package"
    "${PWD}"
    "${HOME}/complete-kubeadm-package"
    "${HOME}/airgap-kubeadm-devops-loop/complete-kubeadm-package"
    "${HOME}/offline/complete-kubeadm-package"
    "/home/${OWNER}/complete-kubeadm-package"
    "/home/${OWNER}/airgap-kubeadm-devops-loop/complete-kubeadm-package"
    "/home/${OWNER}/offline/complete-kubeadm-package"
    "/home/admin/offline/complete-kubeadm-package"
)
for root in "${CANDIDATE_ROOTS[@]}"; do
    if [[ -f "${root}/cert-manager/cert-manager.yaml" \
        && -f "${root}/matrix/components.yaml" \
        && -f "${root}/emissary/emissary-crds-3.9.1.yaml" \
        && -f "${root}/emissary/emissary-ingress/Chart.yaml" \
        && -f "${root}/nfs-provisioner/nfs-provisioner-v4.0.2.tar" ]]; then
        PKG_ROOT="$(readlink -f "$root")"
        break
    fi
done
[[ -n "$PKG_ROOT" ]] || die "complete-kubeadm-package not found. Expected it beside this script or one directory up (airgap-kubeadm-devops-loop/complete-kubeadm-package)."

NFS_DIR="${PKG_ROOT}/nfs-provisioner"
NFS_TAR="${NFS_DIR}/nfs-provisioner-v4.0.2.tar"
NFS_CHART="${NFS_DIR}/nfs-subdir-external-provisioner-4.0.18.tgz"
NFS_IMAGE="registry.k8s.io/sig-storage/nfs-subdir-external-provisioner:v4.0.2"

need_cmd kubectl
need_cmd python3
need_cmd ctr

if [[ -z "${KUBECONFIG:-}" && -f /etc/kubernetes/admin.conf ]]; then
    export KUBECONFIG=/etc/kubernetes/admin.conf
fi
kubectl get --raw=/readyz >/dev/null 2>&1 || die "kubectl cannot reach the API. Run this on the first master."

log "5-prepare-loop.sh starting"
log "package=${PKG_ROOT}"
log "installs metrics-server, cert-manager, and Emissary"
log "does not install Istio, Gateway API, or Longhorn"
log "log_file=${LOG_FILE}"
ok "API is ready (${KUBECONFIG:-default kubeconfig})"

step "Set kube-proxy to nftables"
ensure_kube_proxy_nftables

### metrics-server ###
step "Deploy metrics-server"
METRICS_YAML="${PKG_ROOT}/matrix/components.yaml"
[[ -f "$METRICS_YAML" ]] || die "Missing $METRICS_YAML"
kubectl apply -f "$METRICS_YAML"
clear_api_env kube-system deploy metrics-server
wait_rollout kube-system deploy metrics-server 180s || warn "metrics-server rollout not ready yet"
ok "metrics-server applied"

### cert-manager ###
step "Deploy cert-manager"
CM_YAML="${PKG_ROOT}/cert-manager/cert-manager.yaml"
[[ -f "$CM_YAML" ]] || die "Missing $CM_YAML"
kubectl apply -f "$CM_YAML"
kubectl wait --for=condition=Established crd/certificates.cert-manager.io --timeout=120s
clear_api_env cert-manager deploy cert-manager
clear_api_env cert-manager deploy cert-manager-cainjector
clear_api_env cert-manager deploy cert-manager-webhook
wait_rollout cert-manager deploy cert-manager 180s
wait_rollout cert-manager deploy cert-manager-cainjector 180s
wait_rollout cert-manager deploy cert-manager-webhook 180s
ok "cert-manager is ready"

### Emissary ###
step "Deploy Emissary Ingress"
if [[ "$(basename "$SCRIPT_DIR")" == "single-node" ]]; then
    kubectl taint nodes --all node-role.kubernetes.io/control-plane:NoSchedule- >/dev/null 2>&1 || true
    kubectl taint nodes --all node-role.kubernetes.io/master:NoSchedule- >/dev/null 2>&1 || true
    ok "Single node: control-plane taints removed. Deployments schedule on this node."
fi
ensure_helm3 || die "Helm 3.7.2 is required"
EMISSARY_DIR="${EMISSARY_DIR:-${SCRIPT_DIR}/../complete-kubeadm-package/emissary}"
EMISSARY_DIR="$EMISSARY_DIR" "$0" --emissary
ok "Emissary Ingress is ready"

### NFS image, not installed ###
step "Load nfs-subdir-external-provisioner image"
[[ -f "$NFS_TAR" ]] || die "Missing $NFS_TAR"
[[ -f "$NFS_CHART" ]] || die "Missing $NFS_CHART"
if ctr -n k8s.io images ls -q | grep -F "$NFS_IMAGE" >/dev/null 2>&1; then
    ok "Image already in containerd: $NFS_IMAGE"
else
    log "Importing $NFS_TAR"
    ctr -n k8s.io images import "$NFS_TAR" || ctr -n k8s.io images import --all-platforms "$NFS_TAR"
    ctr -n k8s.io images ls -q | grep -F "$NFS_IMAGE" >/dev/null 2>&1 || die "Import finished but $NFS_IMAGE is not in namespace k8s.io"
    ok "Imported $NFS_IMAGE"
fi
ok "Helm chart is on disk: $NFS_CHART"
if [[ -x /usr/local/bin/helm ]]; then
    ok "helm $(helm version --template '{{.Version}}' 2>/dev/null || echo unknown) is installed. Helm 4.3.1 replaces it after the NFS provisioner, for HCL DevOps Loop."
else
    warn "helm is not installed on this host. The image and chart are ready. Install helm before the nfs-provisioner command below."
fi

step "Finish a Longhorn namespace left Terminating by the previous run"
if kubectl get ns longhorn-system >/dev/null 2>&1; then
    if ! finish_terminating_longhorn; then
        err "Namespace longhorn-system is still Terminating"
    elif kubectl get ns longhorn-system >/dev/null 2>&1; then
        err "Namespace longhorn-system is present. This script does not install or remove Longhorn."
    else
        ok "Finished the Terminating longhorn-system namespace"
    fi
else
    ok "Longhorn is not installed"
fi

step "Verify cluster workloads"
not_ready="$(kubectl get nodes --no-headers 2>/dev/null | awk '$2 != "Ready" { print }' || true)"
if [[ -n "$not_ready" ]]; then
    err "A node is not Ready:"
    printf '%s\n' "$not_ready"
else
    ok "All nodes are Ready"
fi

for item in \
    "kube-system deploy coredns" \
    "kube-system ds calico-node" \
    "kube-system deploy calico-kube-controllers" \
    "kube-system deploy metrics-server" \
    "cert-manager deploy cert-manager" \
    "cert-manager deploy cert-manager-cainjector" \
    "cert-manager deploy cert-manager-webhook"
do
    read -r ns kind name <<<"$item"
    if kubectl -n "$ns" rollout status "$kind/$name" --timeout=60s >/dev/null 2>&1; then
        ok "$ns/$name is ready"
    else
        err "$ns/$name is not ready"
    fi
done

step "Verify Emissary"
if ! kubectl -n emissary-system rollout status deploy/emissary-apiext --timeout=60s >/dev/null 2>&1; then
    err "emissary-system/emissary-apiext is not ready"
else
    ok "emissary-apiext is ready"
fi
eps="$(kubectl -n emissary-system get endpoints emissary-apiext -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null || true)"
if [[ -n "$eps" ]]; then
    ok "emissary-apiext has endpoints: $eps"
else
    err "emissary-apiext has no ready endpoints"
fi
wh_name="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.name}' 2>/dev/null || true)"
wh_ns="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.namespace}' 2>/dev/null || true)"
wh_port="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.port}' 2>/dev/null || true)"
wh_path="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.path}' 2>/dev/null || true)"
wh_ca="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.caBundle}' 2>/dev/null || true)"
if [[ "$wh_name" == "emissary-apiext" && "$wh_ns" == "emissary-system" && "$wh_port" == "443" && "$wh_path" == "/webhooks/crd-convert" && -n "$wh_ca" ]]; then
    ok "Emissary conversion webhook is emissary-system/emissary-apiext:443/webhooks/crd-convert (caBundle length=${#wh_ca})"
else
    err "Emissary conversion webhook is not the on-prem Service webhook (${wh_ns}/${wh_name}:${wh_port}${wh_path})"
fi
probe="$(mktemp)"
for api in getambassador.io/v2 getambassador.io/v3alpha1; do
    cat >"$probe" <<EOF
apiVersion: ${api}
kind: Module
metadata:
  name: loop-prepare-probe
  namespace: emissary
spec:
  config: {}
EOF
    if kubectl apply --dry-run=server --request-timeout=15s -f "$probe" >/dev/null 2>"${probe}.err"; then
        ok "Emissary Module API accepts ${api}"
    else
        err "Emissary Module API rejected ${api}: $(tr '\n' ' ' <"${probe}.err" | head -c 200)"
    fi
done
rm -f "$probe" "${probe}.err"
if kubectl -n emissary rollout status deploy/emissary-ingress --timeout=60s >/dev/null 2>&1; then
    ok "emissary/emissary-ingress is ready"
else
    err "emissary/emissary-ingress is not ready"
fi
if ctr -n k8s.io images ls -q | grep -Fxq 'docker.io/library/emissary:3.12.2'; then
    ok "Emissary image is in containerd"
else
    err "Emissary image docker.io/library/emissary:3.12.2 is not in containerd"
fi

step "Confirm Istio, Gateway API, and Longhorn are not installed"
if kubectl get ns istio-system >/dev/null 2>&1; then
    err "Namespace istio-system is present. This script does not install Istio."
else
    ok "Istio is not installed"
fi
if kubectl get crd -o name 2>/dev/null | grep -q '\.gateway\.networking\.k8s\.io$'; then
    err "Gateway API CRDs are present. This script does not install them."
else
    ok "Gateway API is not installed"
fi
if kubectl get ns longhorn-system >/dev/null 2>&1; then
    err "Namespace longhorn-system still exists"
else
    ok "Longhorn is not installed"
fi
if kubectl get sc longhorn >/dev/null 2>&1; then
    err "StorageClass longhorn still exists"
else
    ok "StorageClass longhorn is not present"
fi

step "Verify NFS provisioner is loaded and not deployed yet"
if ctr -n k8s.io images ls -q | grep -F "$NFS_IMAGE" >/dev/null 2>&1; then
    ok "NFS provisioner image is loaded: $NFS_IMAGE"
else
    err "NFS provisioner image is missing from containerd"
fi
if [[ -f "$NFS_CHART" ]]; then
    ok "NFS provisioner chart is ready to install"
else
    err "NFS provisioner chart is missing"
fi
if kubectl get deploy -A -o name 2>/dev/null | grep -q 'nfs-subdir-external-provisioner'; then
    warn "An nfs-subdir-external-provisioner Deployment is already in the cluster. This script does not install it."
else
    ok "NFS provisioner is not deployed yet. Install it in namespace nfs-provisioner after the NFS server is ready."
fi

step "Summary"
kubectl get nodes -o wide
kubectl get pod -A -o wide
printf '\nStorageClasses:\n'
kubectl get sc || true
printf '\nEmissary service:\n'
kubectl get svc -n emissary -o wide || true

if [[ -n "${NFS_SERVER:-}" && -n "${NFS_PATH:-}" ]]; then
    step "Install the NFS provisioner with Helm 3.7.2"
    ensure_helm3 || die "Helm 3.7.2 is required"
    helm upgrade --install nfs-provisioner "$NFS_CHART" \
        --set nfs.server="$NFS_SERVER" \
        --set nfs.path="$NFS_PATH" \
        --set storageClass.defaultClass=true \
        --namespace nfs-provisioner \
        --create-namespace
    ok "NFS provisioner points at ${NFS_SERVER}:${NFS_PATH}"
    ensure_helm4 || die "Helm 4.3.1 is required"
    ok "Helm $(helm version --template '{{.Version}}') is in place for HCL DevOps Loop"
else
    printf '\n============================================================\n'
    printf 'NFS provisioner is not installed. When the export exists:\n\n'
    printf 'NFS_SERVER=<ip> NFS_PATH=<export> sudo ./5-prepare-loop.sh\n'
    printf '============================================================\n\n'
fi

if [[ "$FAIL" -ne 0 ]]; then
    die "loop-prepare finished with failures. Log: $LOG_FILE"
fi
ok "loop-prepare finished. Log: $LOG_FILE"
