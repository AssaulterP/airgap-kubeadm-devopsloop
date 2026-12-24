#!/usr/bin/env bash
# Check that this cluster can take an HCL DevOps Loop install.
# Looks at the node, Kubernetes, Calico, kube-proxy, CoreDNS,
# cert-manager, metrics-server, Emissary, and storage.
# Does not install or change anything.
#
#   sudo ./verify-loop.sh

set -u
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

PASS=0
FAIL=0
WARN=0

ok()   { PASS=$((PASS + 1)); printf '[OK]   %s\n' "$*"; }
bad()  { FAIL=$((FAIL + 1)); printf '[FAIL] %s\n' "$*"; }
note() { WARN=$((WARN + 1)); printf '[WARN] %s\n' "$*"; }

rollout_ok() {
    local ns="$1" kind="$2" name="$3"
    if kubectl -n "$ns" rollout status "$kind/$name" --timeout=20s >/dev/null 2>&1; then
        ok "$ns/$kind/$name is ready"
    else
        bad "$ns/$kind/$name is not ready"
    fi
}

printf 'HCL DevOps Loop infrastructure check\n\n'

if ! command -v kubectl >/dev/null 2>&1; then
    bad "kubectl is not installed"
    printf '\n%d passed, %d failed, %d warnings\n' "$PASS" "$FAIL" "$WARN"
    exit 1
fi
if ! kubectl get nodes >/dev/null 2>&1; then
    bad "kubectl cannot read the cluster"
    printf '\n%d passed, %d failed, %d warnings\n' "$PASS" "$FAIL" "$WARN"
    exit 1
fi
ok "kubectl can read the cluster"

not_ready="$(kubectl get nodes --no-headers 2>/dev/null | awk '$2 != "Ready" { print $1" "$2 }')"
node_count="$(kubectl get nodes --no-headers 2>/dev/null | wc -l)"
if [[ -n "$not_ready" ]]; then
    bad "a node is not Ready: $(echo "$not_ready" | tr '\n' ' ')"
else
    ok "all ${node_count} node(s) are Ready"
fi
if [[ "$(basename "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)")" == "single-node" ]]; then
    if kubectl describe node "$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')" 2>/dev/null | grep -q 'node-role.kubernetes.io/control-plane:NoSchedule'; then
        bad "this single-node cluster still has the control-plane NoSchedule taint, so Loop pods will not schedule here"
    else
        ok "single node can schedule workloads on this machine"
    fi
fi

if [[ -r /proc/swaps ]] && awk 'NR>1 { found=1 } END { exit !found }' /proc/swaps; then
    bad "swap is enabled on this node"
else
    ok "swap is off on this node"
fi
if [[ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null || echo 0)" == "1" ]]; then
    ok "net.ipv4.ip_forward is 1 on this node"
else
    bad "net.ipv4.ip_forward is not 1 on this node"
fi

printf '\nKubernetes and networking\n'
for item in \
    "kube-system deploy coredns" \
    "kube-system ds kube-proxy" \
    "kube-system ds calico-node" \
    "kube-system deploy calico-kube-controllers"
do
    # shellcheck disable=SC2086
    rollout_ok $item
done

proxy_mode="$(kubectl -n kube-system get cm kube-proxy -o jsonpath='{.data.config\.conf}' 2>/dev/null | awk '/^mode:/ { gsub(/"/, "", $2); print $2; exit }')"
case "$proxy_mode" in
    nftables) ok "kube-proxy mode is nftables" ;;
    "") bad "kube-proxy mode is empty. On this RHEL an empty mode is iptables and resets node-to-pod connections" ;;
    *) bad "kube-proxy mode is ${proxy_mode}. This cluster needs nftables" ;;
esac

if kubectl -n kube-system get cm coredns -o jsonpath='{.data.Corefile}' 2>/dev/null | grep -q 'devops-loop-emissary'; then
    ok "CoreDNS sends the Loop ingress name to the Emissary Service"
else
    note "CoreDNS has no Loop ingress rewrite. Pods calling the public ingress name can fail with HTTP 000"
fi

printf '\ncert-manager and metrics-server\n'
if kubectl get crd certificates.cert-manager.io >/dev/null 2>&1; then
    ok "cert-manager CRDs are installed"
else
    bad "cert-manager CRDs are missing. Loop needs cert-manager"
fi
rollout_ok cert-manager deploy cert-manager
rollout_ok cert-manager deploy cert-manager-cainjector
rollout_ok cert-manager deploy cert-manager-webhook
rollout_ok kube-system deploy metrics-server

printf '\nEmissary\n'
if kubectl get crd modules.getambassador.io >/dev/null 2>&1 \
    && kubectl get crd mappings.getambassador.io >/dev/null 2>&1 \
    && kubectl get crd hosts.getambassador.io >/dev/null 2>&1 \
    && kubectl get crd listeners.getambassador.io >/dev/null 2>&1; then
    ok "Emissary CRDs are installed"
else
    bad "Emissary CRDs are missing. Loop needs the 3.9.1 getambassador.io CRDs"
fi
rollout_ok emissary-system deploy emissary-apiext
eps="$(kubectl -n emissary-system get endpoints emissary-apiext -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null || true)"
if [[ -n "$eps" ]]; then
    ok "emissary-apiext has endpoints"
else
    bad "emissary-apiext has no ready endpoints, so CRD conversion will fail"
fi
wh_name="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.name}' 2>/dev/null || true)"
wh_ns="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.namespace}' 2>/dev/null || true)"
wh_port="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.port}' 2>/dev/null || true)"
wh_path="$(kubectl get crd modules.getambassador.io -o jsonpath='{.spec.conversion.webhook.clientConfig.service.path}' 2>/dev/null || true)"
if [[ "$wh_name" == "emissary-apiext" && "$wh_ns" == "emissary-system" && "$wh_port" == "443" && "$wh_path" == "/webhooks/crd-convert" ]]; then
    ok "Emissary conversion webhook is emissary-system/emissary-apiext:443"
else
    bad "Emissary conversion webhook is ${wh_ns:-missing}/${wh_name:-missing}:${wh_port:-missing}${wh_path:-}"
fi
if kubectl -n emissary get deploy -l app.kubernetes.io/instance=emissary-ingress --no-headers 2>/dev/null | grep -q .; then
    ok "Emissary release label app.kubernetes.io/instance=emissary-ingress is present"
else
    bad "no Deployment is labeled app.kubernetes.io/instance=emissary-ingress. Loop waits on that label"
fi
rollout_ok emissary deploy emissary-ingress

svc_ports="$(kubectl -n emissary get svc emissary-ingress -o jsonpath='{range .spec.ports[*]}{.port}{" "}{end}' 2>/dev/null || true)"
missing_ports=""
for port in 443 80 7919 7920 9022; do
    if [[ " $svc_ports " != *" $port "* ]]; then
        missing_ports="${missing_ports} ${port}"
    fi
done
if [[ -z "$svc_ports" ]]; then
    bad "Service emissary/emissary-ingress does not exist"
elif [[ -n "$missing_ports" ]]; then
    bad "Service emissary-ingress is missing Loop ports:${missing_ports}"
else
    ok "Service emissary-ingress has ports 443 80 7919 7920 9022"
fi
ext="$(kubectl -n emissary get svc emissary-ingress -o jsonpath='{.spec.externalIPs[*]}' 2>/dev/null || true)"
if [[ -n "$ext" ]]; then
    ok "Service emissary-ingress externalIP is ${ext}. Use that as INGRESS_IP"
else
    bad "Service emissary-ingress has no externalIP. Loop calls https://<DOMAIN> and DOMAIN can be <INGRESS_IP>.nip.io or any other name"
fi
image="$(kubectl -n emissary get deploy emissary-ingress -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)"
if [[ "$image" == *":3.12.2" ]]; then
    ok "Emissary data plane image is ${image}"
elif [[ -n "$image" ]]; then
    note "Emissary data plane image is ${image}. The Loop chart in this package was installed with 3.12.2"
else
    bad "Emissary data plane image could not be read"
fi

printf '\nStorage\n'
if kubectl get sc --no-headers 2>/dev/null | grep -q .; then
    ok "a StorageClass exists"
    if kubectl get sc -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}{"\n"}{end}' 2>/dev/null | grep -q 'true'; then
        ok "a default StorageClass is set"
    else
        note "no StorageClass is marked default. Loop PVCs need a default class or an explicit class"
    fi
else
    bad "no StorageClass exists. Loop cannot create volumes"
fi
if kubectl get deploy -A -o name 2>/dev/null | grep -q 'nfs-subdir-external-provisioner'; then
    ok "NFS subdir provisioner is deployed"
else
    note "NFS subdir provisioner is not deployed. Set NFS_SERVER and NFS_PATH and rerun 5-prepare-loop.sh"
fi

printf '\nNot used by this Loop install\n'
if kubectl get ns istio-system >/dev/null 2>&1; then
    note "namespace istio-system exists. This install does not use Istio"
else
    ok "Istio is not installed"
fi
if kubectl get crd gateways.gateway.networking.k8s.io >/dev/null 2>&1; then
    note "Gateway API CRDs exist. This install does not use them"
else
    ok "Gateway API is not installed"
fi
if kubectl get ns longhorn-system >/dev/null 2>&1 || kubectl get sc longhorn >/dev/null 2>&1; then
    note "Longhorn is present. This install uses NFS, not Longhorn"
else
    ok "Longhorn is not installed"
fi

printf '\n%d passed, %d failed, %d warnings\n' "$PASS" "$FAIL" "$WARN"
if [[ "$FAIL" -ne 0 ]]; then
    printf 'The cluster is not ready for HCL DevOps Loop.\n'
    exit 1
fi
printf 'Infrastructure checks passed. Install Loop with loops-deployment-setup/HCL-loop-K8s-install.sh\n'
exit 0
