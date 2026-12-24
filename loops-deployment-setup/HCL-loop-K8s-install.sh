#Required
#External fully qualified domain name of the cluster
#
#See Installation of DevOps Loop documentation for more details:
#https://help.hcl-software.com/devops/loop/2.0.2/docs/topics/c_install.html

INGRESS_IP=10.3.78.61

DOMAIN=${INGRESS_IP}.nip.io

#Required
#Set value to 'true' to accept the license.
ACCEPT_LICENSE=true

ROOT_DIR=/var/installers/hcl-install/hcl-devops-loop

#Required
#Hostname of HCL MHS license server eg. https://hcl.com:443
LICENSE_SERVER=https://10.3.78.63:65535
#License Pool ID (obtained from MHS)
LICENSE_ID=nw328yt9p94awbikxfxbcpyyc2ebz23kbizrjcb48m7idatf

#Required
#SMTP Server configuration
EMAIL_SERVER_HOST=
EMAIL_SERVER_PORT=
EMAIL_FROM_ADDRESS=

#Optional
#Additional SMTP Server configuration
EMAIL_SERVER_USERNAME=""
EMAIL_SERVER_PASSWORD=""
EMAIL_SERVER_STARTTLS=false
EMAIL_SERVER_SMTPS=false

IMAGE_REGISTRY="registry.devopsloop.in:443/loopimages"
EXTERNAL_IMAGE_REGISTRY="registry.devopsloop.in:443/loopimages"

#Required
#Secure seed required to generate passwords
#A random string
#Unrecoverable so keep it safe
PASSWORD_SEED=secret

INGRESS_FORWARDING=true

#Specify the TLS secret name in your namespace as necessary.
#
#See Installation of DevOps Loop documentation for more details:
#https://www.ibm.com/docs/en/devops-loop/2.0.2?topic=installation-devops-loop
TLS_CERT_SECRET_NAME=devops-loop-tls-secret

#Set SELF_SIGNED=true to generate and use a self-signed certificate for the
#installation of DevOps Loop
SELF_SIGNED=true

#Alternative RWX storage class
#See Storage
#For example: ibmc-file-gold-gid
RWX_STORAGE_CLASS=nfs-provisioner

#Alternative RWO storage class
#See Storage
#For example: ibmc-block-gold
RWO_STORAGE_CLASS=nfs-provisioner

# External MongoDB Configuration
MONGODB_HOST=10.3.78.61
MONGODB_PORT=27017
MONGODB_DATABASE=loop
MONGODB_USERNAME=admin
MONGODB_PASSWORD=2ffc7d34ef42c3f88efeaefe5cf97100

#Optional Appscan integration
APP_SCAN_ENABLED=false
# Required only when APP_SCAN_ENABLED=true
# External URL for AppScan (e.g. https://cloud.appscan.com)
APPSCAN_EXTERNAL_URL=

# Optional Harbor integration
HARBOR_ENABLED=false

# Required only when HARBOR_ENABLED=true
HARBOR_S3_BUCKET=hcl-devops-loop-airgapped
HARBOR_S3_REGION=us-east-1
HARBOR_S3_ENDPOINT=https://s3.us-east-1.amazonaws.com

# Harbor Trivy cache storage class
#See Storage
#For example: ibmc-file-gold-gid
HARBOR_TRIVY_STORAGE_CLASS=nfs-storage

# Harbor OIDC admin group in Keycloak
# Users in this group become Harbor system administrators.
HARBOR_OIDC_ADMIN_GROUP=

#Required
NAMESPACE=devops-loop
HELM_NAME=devops-loop
LOOP_CHART_VERSION=2.0.201

#Optional Additional Helm options
ADDITIONAL_HELM_OPTIONS=""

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

run_install() {

  if ! kubectl get namespace ${NAMESPACE} > /dev/null 2>&1; then
    kubectl  create namespace ${NAMESPACE} || { echo "Failed to create namespace"; return 1; }
  fi

  # ------------------------------------------------------------
# External MongoDB
# ------------------------------------------------------------

echo "Using external MongoDB at ${MONGODB_HOST}:${MONGODB_PORT}"

if [ -z "${MONGODB_HOST}" ] || \
   [ -z "${MONGODB_PORT}" ] || \
   [ -z "${MONGODB_DATABASE}" ] || \
   [ -z "${MONGODB_USERNAME}" ] || \
   [ -z "${MONGODB_PASSWORD}" ]; then
    echo "ERROR: External MongoDB configuration is incomplete."
    return 1
fi

echo "Testing connectivity to MongoDB ${MONGODB_HOST}:${MONGODB_PORT}..."

if ! timeout 5 bash -c "</dev/tcp/${MONGODB_HOST}/${MONGODB_PORT}" 2>/dev/null; then
    echo "ERROR: Cannot connect to MongoDB at ${MONGODB_HOST}:${MONGODB_PORT}"
    return 1
fi

echo "MongoDB TCP connectivity test passed."

MONGO_URL="mongodb://${MONGODB_USERNAME}:${MONGODB_PASSWORD}@${MONGODB_HOST}:${MONGODB_PORT}/${MONGODB_DATABASE}?authSource=admin&retryWrites=false"

echo "Creating/updating mongodb-url-secret..."

kubectl create secret generic mongodb-url-secret \
    --namespace "${NAMESPACE}" \
    --from-literal=password="${MONGO_URL}" \
    --dry-run=client -o yaml | kubectl apply -f - || {
        echo "Failed to create/update MongoDB secret"
        return 1
    }

echo "mongodb-url-secret configured successfully."

      
  if [ "${SELF_SIGNED}" = "true" ]; then
    export TLS_CERT_SECRET_NAME=devops-loop-tls-secret

    echo "Generating self-signed certificate for ${DOMAIN}..."

    rm -f key.pem cert.pem

    openssl genrsa -out key.pem 2048

    openssl req -new -x509 \
      -key key.pem \
      -out cert.pem \
      -days 365 \
      -subj "/CN=${DOMAIN}" \
      -addext "subjectAltName = DNS:${DOMAIN},DNS:*.${DOMAIN}" \
      -addext "basicConstraints = critical,CA:true" \
      -addext "keyUsage = critical,keyCertSign,cRLSign,digitalSignature,keyEncipherment" \
      -addext "certificatePolicies = 1.2.3.4"

    echo "Updating TLS secret ${TLS_CERT_SECRET_NAME}..."

    kubectl create secret generic "${TLS_CERT_SECRET_NAME}" \
      --type=kubernetes.io/tls \
      --from-file=ca.crt=./cert.pem \
      --from-file=tls.crt=./cert.pem \
      --from-file=tls.key=./key.pem \
      --namespace "${NAMESPACE}" \
      --dry-run=client -o yaml | kubectl apply -f -
  fi

  HELM_OPTIONS="${HELM_OPTIONS:-} \
--set-string global.domain=${DOMAIN} \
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
--set hcl-ucv-prod.secrets.database=mongodb-url-secret \
--set global.security.allowInsecureImages=true \
--set global.externalImageRegistry=${EXTERNAL_IMAGE_REGISTRY} \
--set platform.appscan.enabled=${APP_SCAN_ENABLED} \
--set hcl-devopsplan-prod.control.valkey.enabled=true \
--set hcl-devopsplan-prod.control.valkey.architecture=standalone \
--set-string hcl-devopsplan-prod.control.valkey.global.valkey.password=changeme \
--set hcl-devopsplan-prod.control.valkey.master.count=1 \
--set global.platform.emissary.ingressForwarding.enabled=${INGRESS_FORWARDING}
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

  helm upgrade --install ${HELM_NAME} ${ROOT_DIR} --version ${LOOP_CHART_VERSION} ${HELM_OPTIONS} \
    --set harbor.enabled=false \
    -n ${NAMESPACE} || return 1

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
--set hcl-devopsplan-prod.control.valkey.enabled=true \
--set hcl-devopsplan-prod.control.valkey.architecture=standalone \
--set-string hcl-devopsplan-prod.control.valkey.global.valkey.password=changeme \
--set hcl-devopsplan-prod.control.valkey.master.count=1 \
--set harbor.enabled=false \
--set platform.harbor.enabled=true \
--set-string harbor.jobservice.persistence.storageClass=${RWX_STORAGE_CLASS} \
--set-string harbor.trivy.persistence.storageClass=${HARBOR_TRIVY_STORAGE_CLASS} \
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
  echo "Installing optional Harbor integration..."

  HARBOR_HELM_OPTIONS="${HARBOR_HELM_OPTIONS} ${ADDITIONAL_HELM_OPTIONS}"

  helm upgrade --install ${HELM_NAME} ${ROOT_DIR} -n ${NAMESPACE} -f values-platform-enable.yaml --version ${LOOP_CHART_VERSION} ${HARBOR_HELM_OPTIONS} \
    --hide-notes \
	  --timeout 30m \
    -n ${NAMESPACE} || return 1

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
