#!/bin/bash
#
# Collect describe output and container logs for every pod in a namespace.
# Read-only. Does not change the cluster.
#
# Covers pods that are running and pods that are not:
# Pending, Init:0/N, PodInitializing, CrashLoopBackOff, ImagePullBackOff,
# CreateContainerError, Completed, Failed, and so on.
#
# For each pod it saves:
#   - kubectl describe
#   - logs for every init, app, and ephemeral container
#   - logs from the previous container instance when one exists (restarts)
#
# Usage:
#   bash get-pod-logs.sh <namespace>
#
# Output:
#   get-logs/output/<namespace>/<timestamp>/

set -uo pipefail

if [[ $# -lt 1 || -z "${1:-}" ]]; then
  echo "Usage: bash $0 <namespace>" >&2
  exit 1
fi

NAMESPACE="$1"

if ! command -v kubectl >/dev/null 2>&1; then
  echo "kubectl not found in PATH" >&2
  exit 1
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
STAMP=$(date '+%Y%m%d-%H%M%S')
OUT="${SCRIPT_DIR}/output/${NAMESPACE}/${STAMP}"
mkdir -p "$OUT"

if ! kubectl get namespace "$NAMESPACE" >/dev/null 2>&1; then
  echo "Namespace not found or not accessible: ${NAMESPACE}" >&2
  exit 1
fi

echo "Namespace: ${NAMESPACE}"
echo "Writing to: ${OUT}"

kubectl get pods -n "$NAMESPACE" -o wide >"${OUT}/pods.txt" 2>"${OUT}/pods.error.txt" || true
if [[ ! -s "${OUT}/pods.error.txt" ]]; then
  rm -f "${OUT}/pods.error.txt"
fi

kubectl describe pods -n "$NAMESPACE" >"${OUT}/describe-all-pods.txt" 2>"${OUT}/describe-all-pods.error.txt" || true
if [[ ! -s "${OUT}/describe-all-pods.error.txt" ]]; then
  rm -f "${OUT}/describe-all-pods.error.txt"
fi

kubectl get events -n "$NAMESPACE" --sort-by='.lastTimestamp' >"${OUT}/events.txt" 2>"${OUT}/events.error.txt" || true
if [[ ! -s "${OUT}/events.error.txt" ]]; then
  rm -f "${OUT}/events.error.txt"
fi

mapfile -t PODS < <(kubectl get pods -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')

if [[ ${#PODS[@]} -eq 0 ]]; then
  echo "No pods in namespace ${NAMESPACE}"
  echo "No pods in namespace ${NAMESPACE}" >"${OUT}/SUMMARY.txt"
  exit 0
fi

save_logs() {
  local pod="$1"
  local container="$2"
  local dest_dir="$3"
  local base="${dest_dir}/${container}.log"
  local err="${dest_dir}/${container}.error.txt"
  local prev="${dest_dir}/${container}.previous.log"
  local prev_err="${dest_dir}/${container}.previous.error.txt"

  mkdir -p "$dest_dir"

  # Current logs. Containers that never started (Init:0/N, ContainerCreating,
  # and similar) have no log stream; the error text is kept so that is visible.
  if kubectl logs -n "$NAMESPACE" "$pod" -c "$container" --timestamps >"$base" 2>"$err"; then
    rm -f "$err"
  fi

  # Previous logs exist only after a restart (CrashLoopBackOff and similar).
  if kubectl logs -n "$NAMESPACE" "$pod" -c "$container" --previous --timestamps >"$prev" 2>"$prev_err"; then
    rm -f "$prev_err"
  else
    rm -f "$prev" "$prev_err"
  fi
}

collect_named() {
  local pod="$1"
  local dest_dir="$2"
  shift 2
  local name
  for name in "$@"; do
    [[ -z "$name" ]] && continue
    save_logs "$pod" "$name" "$dest_dir"
  done
}

pod_count=0
for pod in "${PODS[@]}"; do
  [[ -z "$pod" ]] && continue
  pod_count=$((pod_count + 1))
  pod_dir="${OUT}/${pod}"
  mkdir -p "$pod_dir"

  echo "Collecting ${pod}"

  kubectl get pod "$pod" -n "$NAMESPACE" -o wide >"${pod_dir}/status.txt" 2>"${pod_dir}/status.error.txt" || true
  if [[ ! -s "${pod_dir}/status.error.txt" ]]; then
    rm -f "${pod_dir}/status.error.txt"
  fi

  kubectl describe pod "$pod" -n "$NAMESPACE" >"${pod_dir}/describe.txt" 2>"${pod_dir}/describe.error.txt" || true
  if [[ ! -s "${pod_dir}/describe.error.txt" ]]; then
    rm -f "${pod_dir}/describe.error.txt"
  fi

  mapfile -t INITS < <(kubectl get pod "$pod" -n "$NAMESPACE" -o jsonpath='{range .spec.initContainers[*]}{.name}{"\n"}{end}' 2>/dev/null || true)
  mapfile -t CONTAINERS < <(kubectl get pod "$pod" -n "$NAMESPACE" -o jsonpath='{range .spec.containers[*]}{.name}{"\n"}{end}' 2>/dev/null || true)
  mapfile -t EPHEMERAL < <(kubectl get pod "$pod" -n "$NAMESPACE" -o jsonpath='{range .spec.ephemeralContainers[*]}{.name}{"\n"}{end}' 2>/dev/null || true)

  if [[ ${#INITS[@]} -gt 0 ]]; then
    collect_named "$pod" "${pod_dir}/init-containers" "${INITS[@]}"
  fi
  if [[ ${#CONTAINERS[@]} -gt 0 ]]; then
    collect_named "$pod" "${pod_dir}/containers" "${CONTAINERS[@]}"
  fi
  if [[ ${#EPHEMERAL[@]} -gt 0 ]]; then
    collect_named "$pod" "${pod_dir}/ephemeral-containers" "${EPHEMERAL[@]}"
  fi
done

{
  echo "namespace: ${NAMESPACE}"
  echo "pods: ${pod_count}"
  echo "output: ${OUT}"
  echo
  echo "pod status:"
  cat "${OUT}/pods.txt"
} >"${OUT}/SUMMARY.txt"

echo "Done. Collected ${pod_count} pod(s) into ${OUT}"
