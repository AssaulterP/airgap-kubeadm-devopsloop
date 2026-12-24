#!/bin/bash
# Install HCL DevOps Loop on Kubernetes.
# All site settings come from a values file. Default: ./loop-install.values
# Existing HCL-loop-K8s-install_SL.sh is not modified.

set -o pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
VALUES_FILE=${1:-${SCRIPT_DIR}/loop-install.values}

if [ ! -f "${VALUES_FILE}" ]; then
  echo "Values file not found: ${VALUES_FILE}"
  exit 1
fi

# shellcheck disable=SC1090
set -a
source "${VALUES_FILE}"
set +a

require_value() {
  local name="$1"
  local value="$2"
  if [ -z "${value}" ]; then
    echo "Missing ${name} in ${VALUES_FILE}"
    exit 1
  fi
}

require_value DOMAIN "${DOMAIN}"
require_value ACCEPT_LICENSE "${ACCEPT_LICENSE}"
require_value ROOT_DIR "${ROOT_DIR}"
require_value NAMESPACE "${NAMESPACE}"
require_value HELM_NAME "${HELM_NAME}"
require_value PASSWORD_SEED "${PASSWORD_SEED}"
require_value REGISTRY_HOST "${REGISTRY_HOST}"
require_value REGISTRY_PORT "${REGISTRY_PORT}"
require_value REGISTRY_PROJECT "${REGISTRY_PROJECT}"
require_value REGISTRY_USER "${REGISTRY_USER}"
require_value REGISTRY_PASSWORD "${REGISTRY_PASSWORD}"
require_value IMAGE_PULL_SECRET_NAME "${IMAGE_PULL_SECRET_NAME}"
require_value MONGO_CHART_DIR "${MONGO_CHART_DIR}"
require_value MONGO_IMAGE_REPO "${MONGO_IMAGE_REPO}"
require_value MONGO_IMAGE_TAG "${MONGO_IMAGE_TAG}"

if [ "${ACCEPT_LICENSE}" != "true" ]; then
  echo "ACCEPT_LICENSE must be true"
  exit 1
fi

if [ ! -f "${ROOT_DIR}/Chart.yaml" ]; then
  echo "ROOT_DIR is not a Helm chart (Chart.yaml missing): ${ROOT_DIR}"
  exit 1
fi

REGISTRY_SERVER="${REGISTRY_HOST}:${REGISTRY_PORT}"
IMAGE_REGISTRY="${REGISTRY_SERVER}/${REGISTRY_PROJECT}"
EXTERNAL_IMAGE_REGISTRY="${EXTERNAL_IMAGE_REGISTRY:-${IMAGE_REGISTRY}}"
# Full MongoDB image. No Docker Hub default. Host, port, and project come from the values file.
MONGO_IMAGE="${REGISTRY_SERVER}/${REGISTRY_PROJECT}/${MONGO_IMAGE_REPO}:${MONGO_IMAGE_TAG}"
MONGO_NAMESPACE="${MONGO_NAMESPACE:-${NAMESPACE}}"
PLATFORM_VALUES_FILE="${PLATFORM_VALUES_FILE:-values-platform-enable.yaml}"

if [ "${PLATFORM_VALUES_FILE}" = "${PLATFORM_VALUES_FILE#/}" ]; then
  if [ -f "${ROOT_DIR}/${PLATFORM_VALUES_FILE}" ]; then
    PLATFORM_VALUES_FILE="${ROOT_DIR}/${PLATFORM_VALUES_FILE}"
  fi
fi

if [ ! -f "${PLATFORM_VALUES_FILE}" ]; then
  echo "Platform values file not found: ${PLATFORM_VALUES_FILE}"
  exit 1
fi

echo "Using values file: ${VALUES_FILE}"
echo "Image registry: ${IMAGE_REGISTRY}"
echo "MongoDB image: ${MONGO_IMAGE}"
echo "Pull secret: ${IMAGE_PULL_SECRET_NAME} (server ${REGISTRY_SERVER})"

wait_for_secret() {
  local secret_name="$1"
  local timeout_seconds="${2:-900}"
  local waited=0

  echo "Waiting for secret ${secret_name} in namespace ${NAMESPACE}..."

  until kubectl get secret "${secret_name}" -n "${NAMESPACE}" >/dev/null 2>&1; do
    if [ "${waited}" -ge "${timeout_seconds}" ]; then
      echo "Timed out waiting for secret ${secret_name}"
      return 1
    fi
    sleep 10
    waited=$((waited + 10))
  done

  echo "Secret ${secret_name} is available."
}

ensure_image_pull_secret() {
  kubectl create secret docker-registry "${IMAGE_PULL_SECRET_NAME}" \
    --namespace "${NAMESPACE}" \
    --docker-server="${REGISTRY_SERVER}" \
    --docker-username="${REGISTRY_USER}" \
    --docker-password="${REGISTRY_PASSWORD}" \
    --dry-run=client -o yaml | kubectl apply -f - \
    || { echo "Failed to create image pull secret ${IMAGE_PULL_SECRET_NAME}"; return 1; }

  echo "Image pull secret ${IMAGE_PULL_SECRET_NAME} is set for ${REGISTRY_SERVER}."
  if [ -n "${REGISTRY_CA_FILE}" ] && [ ! -f "${REGISTRY_CA_FILE}" ]; then
    echo "REGISTRY_CA_FILE is set but the file does not exist: ${REGISTRY_CA_FILE}"
    return 1
  fi
  if [ -n "${REGISTRY_CA_FILE}" ]; then
    echo "Registry CA file is recorded at ${REGISTRY_CA_FILE}."
    echo "Install that CA into containerd on every node before pods can pull."
    echo "  /etc/containerd/certs.d/${REGISTRY_SERVER}/hosts.toml"
  fi
}

run_install() {
  if ! kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
    kubectl create namespace "${NAMESPACE}" || { echo "Failed to create namespace"; return 1; }
  fi

  ensure_image_pull_secret || return 1

  if ! kubectl get secret mongodb-url-secret --namespace "${NAMESPACE}" >/dev/null 2>&1; then
    MONGO_CHART_VERSION="${MONGO_CHART_VERSION:-14.13.0}"
    MONGO_HELM_RELEASE_NAME="${MONGO_HELM_RELEASE_NAME:-devops-loop-mongo}"
    MONGO_PVC_SIZE="${MONGO_PVC_SIZE:-20Gi}"

    if [ ! -d "${MONGO_CHART_DIR}" ]; then
      echo "MongoDB chart directory not found: ${MONGO_CHART_DIR}"
      return 1
    fi

    echo "Installing MongoDB from ${MONGO_IMAGE}"

    # image.registry is only the host:port. image.repository is project/name.
    # global.imageRegistry is the same host:port so the chart cannot fall back to docker.io.
    # digest is cleared so the chart uses MONGO_IMAGE_TAG from the values file.
    MONGO_INSTALL_OPTIONS="\
      --set global.imageRegistry=${REGISTRY_SERVER} \
      --set global.security.allowInsecureImages=true \
      --set image.registry=${REGISTRY_SERVER} \
      --set image.repository=${REGISTRY_PROJECT}/${MONGO_IMAGE_REPO} \
      --set image.tag=${MONGO_IMAGE_TAG} \
      --set image.digest=null \
      --set persistence.size=${MONGO_PVC_SIZE} \
      --set global.imagePullSecrets[0]=${IMAGE_PULL_SECRET_NAME} \
      --set image.pullSecrets[0]=${IMAGE_PULL_SECRET_NAME}
    "

    if [ -n "${RWO_STORAGE_CLASS}" ]; then
      MONGO_INSTALL_OPTIONS="${MONGO_INSTALL_OPTIONS} --set persistence.storageClass=${RWO_STORAGE_CLASS}"
    fi

    if [ -n "${MONGO_ADDITIONAL_INSTALL_OPTIONS}" ]; then
      MONGO_INSTALL_OPTIONS="${MONGO_INSTALL_OPTIONS} ${MONGO_ADDITIONAL_INSTALL_OPTIONS}"
    fi

    # shellcheck disable=SC2086
    helm upgrade --install "${MONGO_HELM_RELEASE_NAME}" \
      --version "${MONGO_CHART_VERSION}" \
      ${MONGO_INSTALL_OPTIONS} \
      --namespace="${MONGO_NAMESPACE}" \
      --create-namespace \
      "${MONGO_CHART_DIR}" 1>/dev/null || { echo "Failed to install MongoDB"; return 1; }

    MONGODB_ROOT_PASSWORD=$(kubectl get secret --namespace "${NAMESPACE}" "${MONGO_HELM_RELEASE_NAME}-mongodb" -o jsonpath="{.data.mongodb-root-password}" | base64 -d)

    MONGO_URL="mongodb://root:${MONGODB_ROOT_PASSWORD}@${MONGO_HELM_RELEASE_NAME}-mongodb:27017/admin"

    kubectl create secret generic mongodb-url-secret --namespace "${NAMESPACE}" --from-literal=password="${MONGO_URL}" 1>/dev/null || { echo "Failed to create MongoDB secret"; return 1; }
  fi

  if [ "${SELF_SIGNED}" = "true" ]; then
    export TLS_CERT_SECRET_NAME=devops-loop-tls-secret
    if ! kubectl get secret "${TLS_CERT_SECRET_NAME}" --namespace "${NAMESPACE}" >/dev/null 2>&1; then
      openssl genrsa -out key.pem 2048
      openssl req -new -x509 -key key.pem -out cert.pem -days 365 \
        -subj "/CN=${DOMAIN}" -addext "subjectAltName = DNS:${DOMAIN},DNS:*.${DOMAIN}" \
        -addext "certificatePolicies = 1.2.3.4"

      kubectl create secret generic "${TLS_CERT_SECRET_NAME}" \
        --type=kubernetes.io/tls \
        --from-file=ca.crt=./cert.pem \
        --from-file=tls.crt=./cert.pem \
        --from-file=tls.key=./key.pem \
        --namespace "${NAMESPACE}" || { echo "Failed to create TLS secret"; return 1; }
    fi
  fi

  HELM_OPTIONS="${HELM_OPTIONS:-} \
--set global.domain=${DOMAIN} \
--set-literal global.passwordSeed=${PASSWORD_SEED} \
--set global.platform.smtp.sender=${EMAIL_FROM_ADDRESS} \
--set global.platform.smtp.host=${EMAIL_SERVER_HOST} \
--set global.platform.smtp.port=${EMAIL_SERVER_PORT} \
--set global.platform.smtp.username=${EMAIL_SERVER_USERNAME} \
--set global.platform.smtp.password=${EMAIL_SERVER_PASSWORD} \
--set global.platform.smtp.startTLS=${EMAIL_SERVER_STARTTLS} \
--set global.platform.smtp.smtps=${EMAIL_SERVER_SMTPS} \
--set global.hclCertSecretName=${TLS_CERT_SECRET_NAME} \
--set license=${ACCEPT_LICENSE} \
--set hcl-launch-server-prod.extLibVolume.configMapName=user-script \
--set global.security.allowInsecureImages=true \
--set global.externalImageRegistry=${EXTERNAL_IMAGE_REGISTRY} \
--set global.imagePullSecrets[0].name=${IMAGE_PULL_SECRET_NAME} \
--set platform.appscan.enabled=${APP_SCAN_ENABLED}
"
  if [ "${APP_SCAN_ENABLED}" = "true" ] && [ -n "${APPSCAN_EXTERNAL_URL}" ]; then
    HELM_OPTIONS="${HELM_OPTIONS} --set-string platform.appscan.externalURL=${APPSCAN_EXTERNAL_URL}"
  fi

  if [ "${SELF_SIGNED}" = "true" ]; then
    HELM_OPTIONS="${HELM_OPTIONS} --set global.privateCaBundleSecretName=${TLS_CERT_SECRET_NAME}"
    HELM_OPTIONS="${HELM_OPTIONS} --set hcl-devops.ingress.cert.selfSigned=true"
  fi

  if [ -n "${IMAGE_REGISTRY}" ]; then
    HELM_OPTIONS="${HELM_OPTIONS} --set global.imageRegistry=${IMAGE_REGISTRY} \
     --set hcl-devops.imageRegistry=${IMAGE_REGISTRY} \
     --set hcl-velocity.imageRegistry.velocityPath=${VELOCITY_PATH}"
  fi

  if [ -n "${LICENSE_SERVER}" ]; then
    HELM_OPTIONS="${HELM_OPTIONS} \
--set licensing.vendor=HCL \
--set global.hclLicensingURL=${LICENSE_SERVER} \
--set global.hclLicensingID=${LICENSE_ID} \
--set hcl-devops.hclLicensingURL=${LICENSE_SERVER} \
--set hcl-devops.hclLicensingID=${LICENSE_ID}"
  fi

  if [ -n "${RWX_STORAGE_CLASS}" ]; then
    HELM_OPTIONS="${HELM_OPTIONS} --set global.persistence.rwxStorageClass=${RWX_STORAGE_CLASS}"
  fi

  if [ -n "${RWO_STORAGE_CLASS}" ]; then
    HELM_OPTIONS="${HELM_OPTIONS} --set global.persistence.rwoStorageClass=${RWO_STORAGE_CLASS}"
  fi

  HELM_OPTIONS="${HELM_OPTIONS} ${ADDITIONAL_HELM_OPTIONS}"

  # shellcheck disable=SC2086
  helm upgrade --install "${HELM_NAME}" "${ROOT_DIR}" \
    -n "${NAMESPACE}" -f "${PLATFORM_VALUES_FILE}" --create-namespace ${HELM_OPTIONS} || return 1

  if [ "${HARBOR_ENABLED}" != "true" ]; then
    echo "Harbor is disabled. DevOps Loop installation completed."
    return 0
  fi

  echo "Validating Harbor prerequisites..."

  if [ -z "${HARBOR_S3_BUCKET}" ]; then
    echo "HARBOR_S3_BUCKET is required when HARBOR_ENABLED=true"
    return 1
  fi

  if [ -z "${HARBOR_S3_REGION}" ]; then
    echo "HARBOR_S3_REGION is required when HARBOR_ENABLED=true"
    return 1
  fi

  if [ -z "${HARBOR_S3_ENDPOINT}" ]; then
    echo "HARBOR_S3_ENDPOINT is required when HARBOR_ENABLED=true"
    return 1
  fi

  if ! kubectl get secret harbor-s3-secret -n "${NAMESPACE}" >/dev/null 2>&1; then
    echo "harbor-s3-secret is required when HARBOR_ENABLED=true"
    echo "Create it before install:"
    echo "kubectl create secret generic harbor-s3-secret -n ${NAMESPACE} --from-literal=accesskey='<ACCESS_KEY>' --from-literal=secretkey='<SECRET_KEY>'"
    return 1
  fi

  if [ -z "${HARBOR_TRIVY_STORAGE_CLASS}" ] && [ -z "${RWX_STORAGE_CLASS}" ]; then
    echo "Either HARBOR_TRIVY_STORAGE_CLASS or RWX_STORAGE_CLASS is required when HARBOR_ENABLED=true"
    return 1
  fi

  echo "Waiting for Harbor dependency secrets"

  for secret in devops-loop-valkey devops-loop-postgresql; do
    if ! wait_for_secret "${secret}" 1200; then
      echo "WARNING: Required Harbor dependency secret ${secret} was not available within timeout period."
      echo "Skipping Harbor installation/upgrade. DevOps Loop base installation completed successfully."
      echo "After ${secret} is available, rerun this script to enable Harbor."
      return 0
    fi
  done

  REDIS_PASSWORD=$(kubectl get secret devops-loop-valkey \
    -n "${NAMESPACE}" \
    -o jsonpath="{.data.valkey-password}" | base64 -d)

  S3_ACCESS_KEY=$(kubectl get secret harbor-s3-secret \
    -n "${NAMESPACE}" \
    -o jsonpath="{.data.accesskey}" | base64 -d)

  S3_SECRET_KEY=$(kubectl get secret harbor-s3-secret \
    -n "${NAMESPACE}" \
    -o jsonpath="{.data.secretkey}" | base64 -d)

  if [ -z "${HARBOR_OIDC_ADMIN_GROUP}" ]; then
    HARBOR_OIDC_ADMIN_GROUP=harbor-admins
  fi

  echo "Using Harbor OIDC admin group: ${HARBOR_OIDC_ADMIN_GROUP}"
  HARBOR_URL="https://harbor.${DOMAIN}"

  HARBOR_HELM_OPTIONS="${HELM_OPTIONS} \
--set harbor.enabled=true \
--set platform.harbor.enabled=true \
--set-string harbor.externalURL=${HARBOR_URL} \
--set-string harbor.oidc.adminGroup=${HARBOR_OIDC_ADMIN_GROUP} \
--set-string harbor.redis.external.password=${REDIS_PASSWORD} \
--set-string harbor.trivy.externalRedis.password=${REDIS_PASSWORD} \
--set-string harbor.persistence.imageChartStorage.s3.bucket=${HARBOR_S3_BUCKET} \
--set-string harbor.persistence.imageChartStorage.s3.region=${HARBOR_S3_REGION} \
--set-string harbor.persistence.imageChartStorage.s3.regionendpoint=${HARBOR_S3_ENDPOINT} \
--set-string harbor.persistence.imageChartStorage.s3.accesskey=${S3_ACCESS_KEY} \
--set-string harbor.persistence.imageChartStorage.s3.secretkey=${S3_SECRET_KEY}
"

  if [ -n "${HARBOR_TRIVY_STORAGE_CLASS}" ]; then
    HARBOR_HELM_OPTIONS="${HARBOR_HELM_OPTIONS} --set-string harbor.trivy.persistence.storageClass=${HARBOR_TRIVY_STORAGE_CLASS}"
  else
    HARBOR_HELM_OPTIONS="${HARBOR_HELM_OPTIONS} --set-string harbor.trivy.persistence.storageClass=${RWX_STORAGE_CLASS}"
  fi

  echo "Installing optional Harbor integration..."

  HARBOR_HELM_OPTIONS="${HARBOR_HELM_OPTIONS} ${ADDITIONAL_HELM_OPTIONS}"

  # shellcheck disable=SC2086
  helm upgrade --install "${HELM_NAME}" "${ROOT_DIR}" \
    -n "${NAMESPACE}" -f "${PLATFORM_VALUES_FILE}" --create-namespace ${HARBOR_HELM_OPTIONS} || return 1

  echo "DevOps Loop + Harbor installation completed."
  echo ""
  echo "Harbor URL:"
  echo "  https://harbor.${DOMAIN}"
  echo ""
  echo "Monitor Harbor pods:"
  echo "  kubectl get pods -n ${NAMESPACE} | grep harbor"
  echo ""
  echo "Bootstrap Harbor images:"
  echo "  1. Update scripts/harbor/bootstrap-images.txt"
  echo "  2. Run:"
  echo "     DOMAIN=${DOMAIN} NAMESPACE=${NAMESPACE} RELEASE=${HELM_NAME} scripts/harbor/bootstrap-images.sh"
}

run_install
