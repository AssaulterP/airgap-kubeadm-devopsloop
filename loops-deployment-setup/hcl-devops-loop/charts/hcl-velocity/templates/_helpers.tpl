{{/* vim: set filetype=mustache: */}}

{{- define "root.url.appHome" -}}
  {{- $vars := merge (dict) . -}}
  {{- $_ := set $vars "accServicePath" "" -}}
  {{- template "acc.appPath" $vars }}
{{- end -}}

{{- define "root.url.cr" -}}
  {{- $vars := merge (dict) . -}}
  {{- $_ := set $vars "accServicePath" "deploymentPlans" -}}
  {{- template "acc.appPath" $vars }}
{{- end -}}

{{- define "root.url.securityAuth" -}}
  {{- $vars := merge (dict) . -}}
  {{- $_ := set $vars "accServicePath" "security-api/auth" -}}
  {{- template "acc.appPath" $vars }}
{{- end -}}

{{- define "root.url.securityApiHost" -}}
  {{- $vars := merge (dict) . -}}
  {{- $_ := set $vars "accServicePath" "security-api" -}}
  {{- template "acc.appPath" $vars }}
{{- end -}}

{{- define "root.url.mapApi" -}}
  {{- $vars := merge (dict) . -}}
  {{- $_ := set $vars "accServicePath" "multi-app-pipeline-api" -}}
  {{- template "acc.appPath" $vars }}
{{- end -}}

{{- define "root.url.releaseEventsApi" -}}
  {{- $vars := merge (dict) . -}}
  {{- $_ := set $vars "accServicePath" "release-events-api" -}}
  {{- template "acc.appPath" $vars }}
{{- end -}}

{{- define "root.url.reportingConsumer" -}}
  {{- $vars := merge (dict) . -}}
  {{- $_ := set $vars "accServicePath" "reporting-consumer" -}}
  {{- template "acc.appPath" $vars }}
{{- end -}}

{{- define "acc.appPath" -}}
{{- $ingressPath := .Values.ingress.path | trimSuffix "/" -}}
{{- $domain := include "acc.domain" . -}}
{{- printf "%s://%s:%s%s/%s" .Values.url.protocol $domain (.Values.url.port | toString) $ingressPath .accServicePath -}}
{{- end -}}

{{- define "acc.domain" -}}
{{- if ((.Values.global).domain) -}}
{{ tpl .Values.global.domain . }}
{{- else -}}
{{ tpl .Values.url.domain . }}
{{- end -}}
{{- end -}}

{{- define "acc.nodeAffinity" -}}
nodeAffinity:
  requiredDuringSchedulingIgnoredDuringExecution:
    nodeSelectorTerms:
    - matchExpressions:
      - key: kubernetes.io/arch
        operator: In
        values:
        - amd64
  preferredDuringSchedulingIgnoredDuringExecution:
  - weight: 1
    preference:
      matchExpressions:
      - key: kubernetes.io/arch
        operator: In
        values:
        - amd64
  - weight: 1
    preference:
      matchExpressions:
      - key: acc/workload-class
        operator: In
        values:
        - {{ .accWorkloadClass }}
{{- end -}}

{{- define "acc.resources" -}}
limits:
  memory: {{ (index .Values.resources.limits.memory .accService) | default .Values.resources.limits.memory.default }}
  cpu: {{ (index .Values.resources.limits.cpu .accService) | default .Values.resources.limits.cpu.default }}
  ephemeral-storage: {{ (index .Values.resources.limits.storage .accService) | default .Values.resources.limits.storage.default }}
requests:
  memory: {{ (index .Values.resources.requests.memory .accService) | default .Values.resources.requests.memory.default }}
  cpu: {{ (index .Values.resources.requests.cpu .accService) | default .Values.resources.requests.cpu.default }}
  ephemeral-storage: {{ (index .Values.resources.requests.storage .accService) | default .Values.resources.requests.storage.default }}
{{- end -}}

{{- define "acc.maxOldSpaceSize" -}}
{{- $memoryValue := (index .Values.resources.limits.memory .accService | default .Values.resources.limits.memory.default) -}}
{{- if hasSuffix "Gi" $memoryValue}}
  {{- $memoryValue = (trimSuffix "Gi" $memoryValue | atoi | mul 1073)}}
{{- else if hasSuffix "Mi" $memoryValue}}
  {{- $memoryValue = (trimSuffix "Mi" $memoryValue | atoi | mul 1)}}
{{- else if hasSuffix "Ki" $memoryValue}}
  {{- $memoryValue = (trimSuffix "Ki" $memoryValue | atoi | mul 0.001024 | int)}}
{{- else if hasSuffix "G" $memoryValue}}
  {{- $memoryValue = (trimSuffix "G" $memoryValue | atoi | mul 1000)}}
{{- else if hasSuffix "M" $memoryValue}}
  {{- $memoryValue = (trimSuffix "M" $memoryValue | atoi | mul 1)}}
{{- else if hasSuffix "k" $memoryValue}}
  {{- $memoryValue = (trimSuffix "k" $memoryValue | atoi | mul 0.001 | int)}}
{{- end }}
value: '--max-old-space-size={{ $memoryValue }}'
{{- end -}}

{{- define "acc.productAnnotations" -}}
productName: "DevOps Velocity"
productID: "49333afbd55b467987bfff5305891dd2"
productVersion: '{{ .Chart.Version }}'
{{- end -}}

{{- define "acc.securityContext" -}}
privileged: false
readOnlyRootFilesystem: false
allowPrivilegeEscalation: false
runAsNonRoot: true
runAsUser: {{ ternary "" .Values.runAsUser (eq "null" (toString .Values.runAsUser)) }}
capabilities:
  drop:
  - ALL
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{- define "acc.imagePullSecrets" -}}
{{- if eq (((.Values.global).platform).enabled) (true) }}
{{- with .Values.global.imagePullSecrets }}
  {{- toYaml . }}
{{- end }}
{{- end }}
{{- if .Values.secrets.imagePull }}
- name: {{.Values.secrets.imagePull}}
{{- end }}
{{- end -}}

{{- define "acc.labels" -}}
app: accelerate
app.kubernetes.io/name: accelerate
chart: '{{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}'
helm.sh/chart: '{{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}'
release: '{{ .Release.Name }}'
app.kubernetes.io/instance: {{ .Release.Name }}
heritage: '{{ .Release.Service }}'
app.kubernetes.io/managed-by: '{{ .Release.Service }}'
{{- end -}}

{{- define "acc.specTemplateLabels" -}}
app: accelerate
app.kubernetes.io/name: accelerate
chart: '{{ .Chart.Name }}'
helm.sh/chart: '{{ .Chart.Name }}'
release: '{{ .Release.Name }}'
app.kubernetes.io/instance: {{ .Release.Name }}
heritage: '{{ .Release.Service }}'
app.kubernetes.io/managed-by: '{{ .Release.Service }}'
service: {{ .accService }}
{{- end -}}

{{- define "acc.selector" -}}
app: accelerate
release: {{ .Release.Name }}
service: {{ .accService }}
{{- end -}}

{{- define "acc.livenessProbe" -}}
httpGet:
  path: {{ .accLivenessPath | default "/alive" }}
  port: {{ .accLivenessPort }}
{{ include "acc.livenessProbeTimeouts" . }}
{{- end -}}

{{- define "acc.livenessProbeTimeouts" -}}
initialDelaySeconds: {{ (index .Values.timeouts.liveness.initialDelaySeconds .accService) | default .Values.timeouts.liveness.initialDelaySeconds.default }}
timeoutSeconds: {{ (index .Values.timeouts.liveness.timeoutSeconds .accService) | default .Values.timeouts.liveness.timeoutSeconds.default }}
periodSeconds: {{ (index .Values.timeouts.liveness.periodSeconds .accService) | default .Values.timeouts.liveness.periodSeconds.default }}
failureThreshold: {{ (index .Values.timeouts.liveness.failureThreshold .accService) | default .Values.timeouts.liveness.failureThreshold.default }}
{{- end -}}

{{- define "acc.readinessProbe" -}}
httpGet:
  path: {{ .accReadinessPath | default "/ready" }}
  port: {{ .accReadinessPort }}
{{ include "acc.readinessProbeTimeouts" . }}
{{- end -}}

{{- define "acc.readinessProbeTimeouts" -}}
initialDelaySeconds: {{ (index .Values.timeouts.readiness.initialDelaySeconds .accService) | default .Values.timeouts.readiness.initialDelaySeconds.default }}
timeoutSeconds: {{ (index .Values.timeouts.readiness.timeoutSeconds .accService) | default .Values.timeouts.readiness.timeoutSeconds.default }}
periodSeconds: {{ (index .Values.timeouts.readiness.periodSeconds .accService) | default .Values.timeouts.readiness.periodSeconds.default }}
failureThreshold: {{ (index .Values.timeouts.readiness.failureThreshold .accService) | default .Values.timeouts.readiness.failureThreshold.default }}
{{- end -}}

{{- define "acc.mongoUrl" -}}
{{- if ((.Values.mongo).url) }}
value: {{ .Values.mongo.url }}
{{- else }}
valueFrom:
  secretKeyRef:
    name: {{ .Values.secrets.database }}
    key: password
{{- end }}
{{- end -}}

{{- define "acc.mongoTlsVolumeMount" -}}
{{- if .Values.secrets.mongoTls }}
- name: mongo-ca-volume
  mountPath: /etc/ssl/certs
{{- end }}
{{- end -}}

{{- define "acc.mongoTlsVolume" -}}
{{- if .Values.secrets.mongoTls }}
- name: mongo-ca-volume
  secret:
    secretName: '{{ .Values.secrets.mongoTls }}'
    items:
      - key: mongo.pem
        path: mongo.pem
{{- end }}
{{- end -}}

{{- define "acc.privateCaBundleVolumeMount" -}}
{{- if (.Values.global).privateCaBundleSecretName }}
- name: ca-volume
  mountPath: /opt/dist/ca
{{- end }}
{{- end }}

{{- define "acc.privateCaBundleVolume" -}}
{{- if (.Values.global).privateCaBundleSecretName }}
- name: ca-volume
  secret:
    secretName: '{{ (.Values.global).privateCaBundleSecretName }}'
    items:
      - key: ca.crt
        path: ca.crt
{{- end }}
{{- end }}

{{- define "acc.wrappedVolumeMounts" -}}
{{- $mongoMount := include "acc.mongoTlsVolumeMount" . | trim }}
{{- $caMount := include "acc.privateCaBundleVolumeMount" . | trim }}
{{- if or $mongoMount $caMount }}
volumeMounts:
{{- if $mongoMount }}
{{ $mongoMount | nindent 2 }}
{{- end }}
{{- if $caMount }}
{{ $caMount | nindent 2 }}
{{- end }}
{{- end }}
{{- end -}}

{{- define "acc.wrappedVolumes" -}}
{{- $mongoVol := include "acc.mongoTlsVolume" . | trim }}
{{- $caVol := include "acc.privateCaBundleVolume" . | trim }}
{{- if or $mongoVol $caVol }}
volumes:
{{- if $mongoVol }}
{{ $mongoVol | nindent 2 }}
{{- end }}
{{- if $caVol }}
{{ $caVol | nindent 2 }}
{{- end }}
{{- end }}
{{- end -}}

{{- define "acc.caBundleVolumeMounts" -}}
{{- if (.Values.global).privateCaBundleSecretName }}
volumeMounts:
  {{ include "acc.privateCaBundleVolumeMount" . }}
{{- end }}
{{- end -}}

{{- define "acc.caBundleVolumes" -}}
{{- if (.Values.global).privateCaBundleSecretName }}
volumes:
  {{ include "acc.privateCaBundleVolume" . }}
{{- end }}
{{- end -}}

{{- define "acc.nodeTlsCaEnv" -}}
{{- if (.Values.global).privateCaBundleSecretName }}
- name: NODE_EXTRA_CA_CERTS
  value: '/opt/dist/ca/ca.crt'
{{- end }}
{{- if .Values.disableCertValidation }}
- name: NODE_TLS_REJECT_UNAUTHORIZED
  value: '0'
{{- end }}
{{- end -}}

{{- define "acc.rabbit.nodePort" -}}
{{- if .Values.rabbitmq.nodePort }}
nodePort: {{ .Values.rabbitmq.nodePort }}
{{- end }}
{{- end -}}

{{- define "acc.oidc.client.secret.name" -}}
{{- if ((.Values.platform).oidc).clientSecret -}}
{{ tpl ((.Values.platform).oidc).clientSecret . }}
{{- else -}}
{{ tpl .Values.secrets.tokens . }}
{{- end -}}
{{- end -}}

{{- define "acc.mcp.client.secret.name" -}}
{{- if (((.Values.platform).mcp).oidc).clientSecret -}}
{{ tpl (((.Values.platform).mcp).oidc).clientSecret . }}
{{- else if ((.Values.mcp).clientSecret) -}}
{{ tpl ((.Values.mcp).clientSecret) . }}
{{- else -}}
accelerate-mcp-oauth
{{- end -}}
{{- end -}}

{{- define "acc.image" -}}
{{- if or (.Values.global).imageRegistry .accImageRegistry -}}
{{ trimSuffix "/" (coalesce ((.Values.global).imageRegistry) .accImageRegistry) }}/
{{- end -}}
{{- if .accImageRegistryPath -}}
{{ trimPrefix "/" .accImageRegistryPath }}
{{- end -}}
{{- if (.Values.global).imageRegistry -}}
{{ regexReplaceAll "^.*/" .accImageName "" }}
{{- else -}}
{{.accImageName}}
{{- end -}}
:{{.accImageTag}}
{{- end -}}

{{- define "acc.external.image" -}}

{{- if or (.Values.global).externalImageRegistry .accImageRegistry -}}
{{ trimSuffix "/" (coalesce ((.Values.global).externalImageRegistry) .accImageRegistry) }}/
{{- end -}}
{{- if (.Values.global).externalImageRegistry -}}
{{ regexReplaceAll "^.*/" .accImageName "" }}
{{- else -}}
{{.accImageName}}
{{- end -}}
:{{.accImageTag}}
{{- end -}}

{{- define "acc.rabbitStorageClass" -}}
{{- if ((.Values.global).persistence).rwoStorageClass }}
storageClassName: '{{ ((.Values.global).persistence).rwoStorageClass }}'
{{- end }}
{{- end -}}

{{- define "acc.rabbitSecurityContext" -}}
{{- if not (.Capabilities.APIVersions.Has "security.openshift.io/v1") }}
securityContext:
  fsGroup: {{ .Values.rabbitmq.fsGroup | int }}
{{- end }}
{{- end -}}

{{- define "acc.opensearchSecurityContext" -}}
{{- if not (.Capabilities.APIVersions.Has "security.openshift.io/v1") }}
runAsUser: {{ .Values.opensearch.runAsUser | int }}
fsGroup: {{ .Values.opensearch.fsGroup | int }}
{{- end }}
{{- end -}}

{{- define "acc.livenessProbe.opensearchNode" -}}
tcpSocket:
  port: {{ .accLivenessPort | default 9200 }}
initialDelaySeconds: {{ .accLivenessInitialDelay | default 120 }}
periodSeconds: {{ .accLivenessPeriod | default 30 }}
timeoutSeconds: {{ .accLivenessTimeout | default 1 }}
{{- end }}

{{- define "acc.readinessProbe.opensearchNode" -}}
tcpSocket:
  port: {{ .accReadinessPort | default 9200 }}
initialDelaySeconds: {{ .accReadinessInitialDelay | default 180 }}
periodSeconds: {{ .accReadinessPeriod | default 20 }}
timeoutSeconds: {{ .accReadinessTimeout | default 10 }}
successThreshold: {{ .accReadinessSuccessThreshold | default 1 }}
failureThreshold: {{ .accReadinessFailureThreshold | default 20 }}
{{- end }}

{{- define "acc.livenessProbe.opensearchDashboards" -}}
tcpSocket:
  port: {{ .osdLivenessPort | default 5601 }}
initialDelaySeconds: {{ .osdLivenessInitialDelay | default 120 }}
{{- end }}

{{- define "acc.readinessProbe.opensearchDashboards" -}}
tcpSocket:
  port: {{ .osdReadinessPort | default 5601 }}
initialDelaySeconds: {{ .osdReadinessInitialDelay | default 120 }}
{{- end }}

{{- define "acc.opensearchAppSelector" -}}
app: {{ .osApp  | default "opensearch" }}
{{- end -}}

{{- define "acc.opensearchNodeSelector" -}}
{{ include "acc.opensearchAppSelector" . }}
node: {{ .nodeName | default "node1" }}
{{- end -}}

{{- define "acc.resources.opensearchpods" -}}
limits:
  memory: 4Gi
  cpu: 4
  ephemeral-storage: 2Gi
requests:
  memory: 2Gi
  cpu: 250m
  ephemeral-storage: 2Gi
{{- end -}}