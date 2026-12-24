# HCL DevOps Loop

## Introduction

HCL DevOps Loop is a cloud-based continuous integration platform built on modern, cloud-native technologies that enables product teams to plan, code, test, and deploy the applications and also provides a holistic view of the progress in the DevOps cycle. Loop is built to install on K8s platforms.

## K8s Installation Instructions

## Prerequisites

   1. An available K8s cluster.  

   2. [Install and setup the Helm 3 CLI](https://helm.sh/docs/intro/install/).

   3. A valid public certificates issued by trusted Certificate Authorities (CAs).

   4. For installation instructions and requisite requirements, see Installation of DevOps Loop at <https://help.hcl-software.com/devops/loop/2.0.2.1/docs/topics/c_install.html>
  
   5. Image and Helm Chart - The DevOps Loop images and helm chart can be accessed via the Entitled Registry and public Helm repository.

    * The public Helm chart repository can be accessed at (hclcr.io)  https://hclcr.io/ directions for accessing the DevOps Loop chart will be discussed later in this README.

    * You must obtain a Harbor CLI secret. Login to https://hclcr.io with your HCL softaware ID, selecting LOGIN VIA OIDC PROVIDER, open your User Profile from the top right corner, and copy the CLI secret. Use this string as the CLI secret in the secret docker-registry command.

    * Get a key to the entitled registry
        * An imagePullSecret must be created to be able to authenticate and pull images from the Entitled Registry.  Note: Secrets are namespace scoped, so they must be created in every namespace you plan to install DevOps Loop into.  Following is an example command to create an imagePullSecret named 'hcl-entitlement-key'.

      ```bash
      kubectl create secret docker-registry [secret-name]  \
        --namespace [namespace_name] \
        --docker-username=[Username] \
        --docker-password=[CLI secret] \
        --docker-server=hclcr.io
      ```
  
## Storage

If the cluster default StorageClass does not support the ReadWriteMany (RWX) accessMode, an alternative class must be specified using the following additional helm value: global.persistence.rwxStorageClass  For example, ibmc-file-gold-gid.

ReadWriteOnce (RWO) access mode storage can be configured with the following helm value: global.persistence.rwoStorageClass  For example, ibmc-block-gold.

### Licensing

DevOps Loop requires licenses from My HCL Software (MHS).  You must specify the license server URL and Pool ID during installation.

See the HCL licensing documenation for instructions on how to map licenses and obtain a Pool ID: <https://help.hcl-software.com/hcl-licensing>

### Self-signed TLS and AppScan OIDC trust

When `SELF_SIGNED=true`, the HCL installation script uses
`prepare-self-signed-tls.sh` to create the Loop TLS secret. The helper is
normally available under `hcl-devops-loop/scripts/HCL/`. Install scripts
default to
`CHART_REF=oci://hclcr.io/devops-automation-helm/hcl-devops-loop`; if
`ROOT_DIR` points to a valid local chart directory, the script uses it. If
`ROOT_DIR` does not exist, the script pulls the chart from `CHART_REF` with
`helm pull` and validates `ROOT_DIR/Chart.yaml`. The script no longer deletes
`ROOT_DIR` before pulling, avoiding accidental deletion of user-provided paths.
This lets the script access the helper before Helm install. Set
`ROOT_DIR=/path/to/hcl-devops-loop` to choose an existing local chart, or
`SELF_SIGNED_TLS_SCRIPT=/path/to/prepare-self-signed-tls.sh` for a custom helper
path. For non-prod Helm repo testing, run `helm repo add`/`helm repo update`,
then override the source at runtime, for example
`CHART_REF=hclsoftware/hcl-devops-loop bash <install-script>`. The helper is
invoked through `bash`, so executable permission is not required.

Previously, the self-signed flow used the same certificate for `ca.crt` and
`tls.crt` in `devops-loop-tls-secret`. The current flow creates or reuses a
Root CA and signs a Loop server certificate with it:

```text
ca.crt  = generated or reused Root CA certificate
tls.crt = Loop server certificate signed by that Root CA
tls.key = Loop server private key
```

Preserve the certificate directory, especially `loop-root-ca.crt` and
`loop-root-ca.key`. If the Root CA is reused, AppScan does not need to be
re-run on every Loop upgrade. If the Root CA is deleted or regenerated,
AppScan must be re-run with the new CA.

For AppScan Single VM, trust the Loop Root CA before installing or re-running
AppScan:

```sh
kubectl get secret devops-loop-tls-secret -n <LOOP_NAMESPACE> \
  -o jsonpath='{.data.ca\.crt}' | base64 -d > /tmp/loop-oidc-ca.crt

openssl x509 -in /tmp/loop-oidc-ca.crt -noout -subject -issuer -fingerprint -sha256

scp /tmp/loop-oidc-ca.crt <APPSCAN_USER>@<APPSCAN_SERVER_IP>:/tmp/loop-oidc-ca.crt

cd <APPSCAN_INSTALL_DIR>
sudo ./AppScan360_SingleVMsetup_<VERSION>.run -- "$PWD" prepareCertsFolders

sudo cp /tmp/loop-oidc-ca.crt <APPSCAN_INSTALL_DIR>/certs/oidc/loop-oidc-ca.crt
sudo chmod 644 <APPSCAN_INSTALL_DIR>/certs/oidc/loop-oidc-ca.crt

sudo openssl x509 \
  -in <APPSCAN_INSTALL_DIR>/certs/oidc/loop-oidc-ca.crt \
  -noout -subject -issuer -fingerprint -sha256
```

Install or re-run the AppScan Single VM installer using the supported process.
When prompted for the external domain AppScan can access, enter `<LOOP_HOST>`
without `https://`.

Configure AppScan Authentication Configuration with:

```text
Authorization endpoint:
  https://<LOOP_HOST>/auth/realms/devops-automation
Client ID:
  appscan360
Client Secret:
  value from keycloak-appscan-client-create logs
```

### Optional Harbor integration

Harbor is optional and disabled by default. To install DevOps Loop with Harbor
enabled, set the following value in the installation script:

```sh
HARBOR_ENABLED=true
```

The installer runs the base Loop install with Harbor disabled first. If
`HARBOR_ENABLED=false`, it exits after the base install; if
`HARBOR_ENABLED=true`, it waits for release jobs before the Harbor enablement
upgrade.

Harbor requires S3-compatible object storage. Set these values before running
the installer:

```sh
HARBOR_S3_BUCKET=<bucket-name>
HARBOR_S3_REGION=<region>
HARBOR_S3_ENDPOINT=<s3-compatible-endpoint>
```

Create the Harbor S3 credential secret in the DevOps Loop namespace before
enabling Harbor. The secret must be named `harbor-s3-secret` and must contain
the keys `accesskey` and `secretkey`.

```sh
kubectl create secret generic harbor-s3-secret \
  --namespace <namespace> \
  --from-literal=accesskey='<ACCESS_KEY>' \
  --from-literal=secretkey='<SECRET_KEY>'
```

Harbor Trivy requires a storage class for its cache. Set:

```sh
HARBOR_TRIVY_STORAGE_CLASS=<rwx-storage-class>
```

Optionally set the Harbor OIDC administrator group:

```sh
HARBOR_OIDC_ADMIN_GROUP=<keycloak-group-name>
```

If this value is not set, the installer uses the chart default. Users in this
Keycloak group become Harbor administrators.

After installation, Harbor is available from the DevOps Loop app
launcher/switcher and from the configured Harbor external URL.

To import images into Harbor, update:

```text
scripts/harbor/bootstrap-images.txt
```

Each line uses this format:

```text
source_image target_project target_repo target_tag
```

Example:

```text
registry.example.com/team/application:1.0.0 library application 1.0.0
```

Then run:

```sh
DOMAIN=<domain> NAMESPACE=<namespace> RELEASE=<helm-release> scripts/harbor/bootstrap-images.sh
```

## Install

This installation includes locally deployed databases.  This includes a sample install of MongoDB.

Before you begin, follow requisite steps and configuration at Installation of DevOps Loop:  <https://help.hcl-software.com/devops/loop/2.0.2.1/docs/topics/c_install.html>

```bash
#Required
#External fully qualified domain name of the cluster
#
#See Installation of DevOps Loop documentation for more details:
#https://help.hcl-software.com/devops/loop/2.0.2.1/docs/topics/c_install.html
DOMAIN=

#Required
#Set value to 'true' to accept the license.
ACCEPT_LICENSE=

#Required
#Hostname of HCL MHS license server eg. https://hcl.com:443
LICENSE_SERVER=
#License Pool ID (obtained from MHS)
LICENSE_ID=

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

#Required
#Secure seed required to generate passwords
#A random string
#Unrecoverable so keep it safe
PASSWORD_SEED=

#Specify the TLS secret name in your namespace as necessary.
#
#See Installation of DevOps Loop documentation for more details:
#https://www.ibm.com/docs/en/devops-loop/2.0.2?topic=installation-devops-loop
TLS_CERT_SECRET_NAME=

#Set SELF_SIGNED=true to generate and use a self-signed certificate for the
#installation of DevOps Loop
SELF_SIGNED=

#Alternative RWX storage class
#See Storage
#For example: ibmc-file-gold-gid
RWX_STORAGE_CLASS=

#Alternative RWO storage class
#See Storage
#For example: ibmc-block-gold
RWO_STORAGE_CLASS=

#Optional Appscan integration
APP_SCAN_ENABLED=false
# Required only when APP_SCAN_ENABLED=true
# External URL for AppScan (e.g. https://cloud.appscan.com)
APPSCAN_EXTERNAL_URL=

# Optional Harbor integration
HARBOR_ENABLED=false

# Required only when HARBOR_ENABLED=true
HARBOR_S3_BUCKET=
HARBOR_S3_REGION=
HARBOR_S3_ENDPOINT=

# Harbor Trivy cache storage class
#See Storage
#For example: ibmc-file-gold-gid
HARBOR_TRIVY_STORAGE_CLASS=

# Harbor OIDC admin group in Keycloak
# Users in this group become Harbor system administrators.
HARBOR_OIDC_ADMIN_GROUP=

#Required
NAMESPACE=devops-loop
HELM_NAME=devops-loop
LOOP_CHART_VERSION=2.0.201

#Optional Additional Helm options
ADDITIONAL_HELM_OPTIONS=""

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# Helm chart source. The chart is pulled locally so the install script can use
# scripts/HCL/prepare-self-signed-tls.sh before Helm runs.
CHART_REF="${CHART_REF:-oci://hclcr.io/devops-automation-helm/hcl-devops-loop}"
ROOT_DIR="${ROOT_DIR:-./hcl-devops-loop}"
SELF_SIGNED_TLS_SCRIPT="${SELF_SIGNED_TLS_SCRIPT:-}"

if [ ! -f "${ROOT_DIR}/Chart.yaml" ]; then
  echo "Local chart not found at ${ROOT_DIR}. Pulling ${CHART_REF}..."

  helm pull "${CHART_REF}" --version "${LOOP_CHART_VERSION}" --untar || {
    echo "ERROR: Failed to pull DevOps Loop chart from ${CHART_REF}"
    exit 1
  }

  if [ ! -f "${ROOT_DIR}/Chart.yaml" ]; then
    echo "ERROR: Chart was pulled, but ${ROOT_DIR}/Chart.yaml was not found."
    exit 1
  fi
fi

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

  if ! kubectl get secret mongodb-url-secret --namespace ${NAMESPACE} > /dev/null 2>&1; then

    MONGO_CHART_VERSION="${MONGO_CHART_VERSION:-14.13.0}"
    MONGO_IMAGE_TAG="${MONGO_IMAGE_TAG:-6.0}"
    MONGO_IMAGE_REPO="${MONGO_IMAGE_REPO:-bitnamilegacy/mongodb}"
    MONGO_HELM_RELEASE_NAME="${MONGO_HELM_RELEASE_NAME:-devops-loop-mongo}"
    MONGO_NAMESPACE="${MONGO_NAMESPACE:-${NAMESPACE}}"
    MONGO_PVC_SIZE=${MONGO_PVC_SIZE:-20Gi}

    helm repo add bitnami https://charts.bitnami.com/bitnami --force-update 1> /dev/null

    MONGO_INSTALL_OPTIONS="\
      --set image.repository=${MONGO_IMAGE_REPO} \
      --set image.tag=${MONGO_IMAGE_TAG} \
      --set persistence.size=${MONGO_PVC_SIZE}
    "

    if [ -n "${RWO_STORAGE_CLASS}" ]; then
      MONGO_INSTALL_OPTIONS="${MONGO_INSTALL_OPTIONS} --set persistence.storageClass=${RWO_STORAGE_CLASS}"
    fi

    if [ -n "${MONGO_ADDITIONAL_INSTALL_OPTIONS}" ]; then
      MONGO_INSTALL_OPTIONS="${MONGO_INSTALL_OPTIONS} ${MONGO_ADDITIONAL_INSTALL_OPTIONS}"
    fi

    helm upgrade --install ${MONGO_HELM_RELEASE_NAME} \
      --version ${MONGO_CHART_VERSION} \
      ${MONGO_INSTALL_OPTIONS} \
      --namespace=${MONGO_NAMESPACE} \
      --create-namespace \
      bitnami/mongodb 1> /dev/null || { echo "Failed to install MongoDB"; return 1; }

    MONGODB_ROOT_PASSWORD=$(kubectl  get secret --namespace ${NAMESPACE} ${MONGO_HELM_RELEASE_NAME}-mongodb -o jsonpath="{.data.mongodb-root-password}" | base64 -d)

    MONGO_URL="mongodb://root:${MONGODB_ROOT_PASSWORD}@${MONGO_HELM_RELEASE_NAME}-mongodb:27017/admin"

    kubectl create secret generic mongodb-url-secret --namespace ${NAMESPACE} --from-literal=password="${MONGO_URL}" 1> /dev/null || { echo "Failed to create MongoDB secret"; return 1; }

  fi

  if [ "${SELF_SIGNED}" = "true" ]; then
    TLS_CERT_SECRET_NAME="${TLS_CERT_SECRET_NAME:-devops-loop-tls-secret}"
    CERT_DIR="${CERT_DIR:-./appscan-sso-certs}"

    # Locate the TLS helper from standard chart/script locations.
    # It is invoked through bash, so executable permission is not required.
    SELF_SIGNED_TLS_SCRIPT="${SELF_SIGNED_TLS_SCRIPT:-${SCRIPT_DIR}/HCL/prepare-self-signed-tls.sh}"
    [ -f "${SELF_SIGNED_TLS_SCRIPT}" ] || SELF_SIGNED_TLS_SCRIPT="${ROOT_DIR}/scripts/HCL/prepare-self-signed-tls.sh"
    [ -f "${SELF_SIGNED_TLS_SCRIPT}" ] || SELF_SIGNED_TLS_SCRIPT="${SCRIPT_DIR}/hcl-devops-loop/scripts/HCL/prepare-self-signed-tls.sh"

    if [ ! -f "${SELF_SIGNED_TLS_SCRIPT}" ]; then
      echo "ERROR: prepare-self-signed-tls.sh not found. Set SELF_SIGNED_TLS_SCRIPT or ROOT_DIR."
      return 1
    fi

    bash "${SELF_SIGNED_TLS_SCRIPT}" \
      --domain "${DOMAIN}" \
      --namespace "${NAMESPACE}" \
      --secret-name "${TLS_CERT_SECRET_NAME}" \
      --cert-dir "${CERT_DIR}" || return 1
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
--set platform.appscan.enabled="${APP_SCAN_ENABLED}" \
--set-string platform.appscan.externalURL="${APPSCAN_EXTERNAL_URL}" \
--set platform.appscan.keycloak.enabled="${APP_SCAN_ENABLED}" \
--set-string platform.appscan.keycloak.clientId="appscan360"
"

  if [ "${SELF_SIGNED}" = "true" ]; then
     HELM_OPTIONS="${HELM_OPTIONS} --set global.privateCaBundleSecretName=${TLS_CERT_SECRET_NAME}"
     HELM_OPTIONS="${HELM_OPTIONS} --set hcl-devops.ingress.cert.selfSigned=true"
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

  helm upgrade --install ${HELM_NAME} "${ROOT_DIR}" --version ${LOOP_CHART_VERSION} ${HELM_OPTIONS} \
    --set harbor.enabled=false \
    -n ${NAMESPACE} || return 1

  if [ "${HARBOR_ENABLED}" != "true" ]; then
    echo "Harbor is disabled. DevOps Loop installation completed."
    return 0
  fi

  echo "Waiting for release jobs to complete before enabling Harbor..."
  for job in $(kubectl get jobs -n "${NAMESPACE}" \
    -l "app.kubernetes.io/instance=${HELM_NAME}" \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'); do
    kubectl get job "${job}" -n "${NAMESPACE}" >/dev/null 2>&1 || continue
    kubectl wait --for=condition=complete "job/${job}" -n "${NAMESPACE}" --timeout=900s 2>/dev/null || \
    { kubectl get job "${job}" -n "${NAMESPACE}" >/dev/null 2>&1 && return 1 || continue; }
  done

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

  helm upgrade --install ${HELM_NAME} "${ROOT_DIR}" --version ${LOOP_CHART_VERSION} ${HARBOR_HELM_OPTIONS} \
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
```

## Backup

See Solution Documentation for information on backup.

## Uninstall

Delete the product:

```bash
NAMESPACE=devops-loop
HELM_NAME=devops-loop
helm uninstall $HELM_NAME -n $NAMESPACE
```

The claims and persistent volumes that contain user data are not automatically be deleted. If you re-install the product these resources will be re-used if present.

To delete _EVERYTHING_, including user data contained in claims and persistent volumes

```bash
NAMESPACE=devops-loop
kubectl delete namespace $NAMESPACE
```

Note: This will hang if the namespace contains workload which has not terminated.

### Configuration

| Parameter                                      | Description | Default |
|------------------------------------------------|-------------|---------|
| `license`                                      | Confirmation that the EULA has been accepted. For example `true` | REQUIRED |
| `global.passwordSeed`                          | The seed used to generate all passwords. | REQUIRED |
| `global.platform.smtp.host`                    | SMTP server host  | REQUIRED |
| `global.platform.smtp.port`                    | SMTP server port number | REQUIRED |
| `global.mhsLicenseKeyServer`              	 | Where floating licenses are hosted to entitle use of the product. For example `@ip-address` | REQUIRED |
| `global.platform.smtp.sender`                  | The SMTP sender email address has to delivered from on-boarding process | REQUIRED |
| `global.platform.smtp.username`                | SMTP server username | "" |
| `global.platform.smtp.password`                | SMTP server password | "" |
| `global.platform.smtp.startTLS`                | This parameter sets the mail server to secure protocol using TLS or SSL. Accepted values are:<br>- _true_ to set secure protocol using TLS or SSL.<br>- _false_ to set unsecure protocol | false |
| `global.platform.smtp.smtps`                   | This parameter sets the mail server protocol. Accepted values are:<br>- _true_ to set smtps protocol.<br>- _false_ to set smtp protocol. | false |
| `global.persistence.rwoStorageClass`           | The RWO storageClass to use if the cluster default is not appropriate. | '' |
| `global.persistence.rwxStorageClass`           | The RWX storageClass to use if the cluster default is not appropriate. | '' |

#### Solution Configuration

Additional configuration for solutions is managed via helm parameters. See Solution Documentation for details.

Each helm parameter specific to a solution will be prefixed by its helm chart name.

* **Plan**: `hcl-devopsplan-prod`
* **Test**: `hcl-devops`
* **Deploy**: `hcl-launch-server-prod`
* **Measure**: `hcl-velocity`

For example, to configure a property in the Plan solution, use the following:

```bash
--set hcl-devopsplan-prod.property=value
```

### Solution Documentation

[Plan](https://help.hcl-software.com/devops/plan/index.html)

[Test](https://help.hcl-software.com/devops/test/index.html)

[Deploy](https://help.hcl-software.com/devops/deploy/index.html)

[Measure](https://help.hcl-software.com/devops/velocity/index.html)
