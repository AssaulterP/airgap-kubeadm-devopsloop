{{/*
license  parameter must be set to true
*/}}
{{- define "{{ .Chart.Name }}.licenseValidate" -}}
  {{ $license := .Values.license.accept }}
  {{- if $license  -}}
    true
  {{- end -}}
{{- end -}}

{{- define "{{ .Chart.Name }}.imagePath" -}}
{{- $imagePrefix := "/launch/launch" -}}
{{- if or (eq .Values.global.imageRegistry "hclcr.io") (not .Values.global.imageRegistry) -}}
  {{- printf "hclcr.io%s" $imagePrefix -}}
{{- else if .Values.global.imageRegistry -}}
  {{- .Values.global.imageRegistry | clean | trimSuffix "/" -}}
{{- end -}}
{{- end -}}

{{/* Determine which image to use given the product version. */}}
{{- define "{{ .Chart.Name }}.imageSpec" -}}
{{- $imagePathName := include "{{ .Chart.Name }}.imagePath" . | trim -}}
{{- if eq .Values.version "8.2.2.1" -}}
  {{ $imagePathName }}/server:hcl-8.2.2.1.1190555
{{- else if eq .Values.version "8.2.2.0" -}}
  {{ $imagePathName }}/server:hcl-8.2.2.0.1189892
{{- else if eq .Values.version "8.2.1.0" -}}
  {{ $imagePathName }}/server:hcl-8.2.1.0.ifix01.1187776
{{- else if eq .Values.version "8.2.0.1" -}}
  {{ $imagePathName }}/server:hcl-8.2.0.1.1185406
{{- else if eq .Values.version "8.2.0.0" -}}
  {{ $imagePathName }}/server:hcl-8.2.0.0.1184083
{{- else if eq .Values.version "8.1.2.8" -}}
  {{ $imagePathName }}/server:hcl-8.1.2.8.1190119
{{- else if eq .Values.version "8.1.2.7" -}}
  {{ $imagePathName }}/server:hcl-8.1.2.7.1189743
{{- else if eq .Values.version "8.1.2.6" -}}
  {{ $imagePathName }}/server:hcl-8.1.2.6.1186682
{{- else if eq .Values.version "8.1.2.5" -}}
  {{ $imagePathName }}/server:hcl-8.1.2.5.1184757
{{- else if eq .Values.version "8.1.2.4" -}}
  {{ $imagePathName }}/server:hcl-8.1.2.4.1184049
{{- else if eq .Values.version "8.1.2.3" -}}
  {{ $imagePathName }}/server:hcl-8.1.2.3.1181664
{{- else if eq .Values.version "8.1.2.2" -}}
  {{ $imagePathName }}/server:hcl-8.1.2.2.1180737
{{- else if eq .Values.version "8.1.2.1" -}}
  {{ $imagePathName }}/server:hcl-8.1.2.1.1179682
{{- else if eq .Values.version "8.1.2.0" -}}
  {{ $imagePathName }}/server:hcl-8.1.2.0.1179683
{{- else if eq .Values.version "8.1.1.0" -}}
  {{ $imagePathName }}/server:hcl-8.1.1.0.1175330
{{- else if eq .Values.version "8.1.0.1" -}}
  {{ $imagePathName }}/server:hcl-8.1.0.1.1173164
{{- else if eq .Values.version "8.1.0.0" -}}
  {{ $imagePathName }}/server:hcl-8.1.0.0.1172229
{{- else if eq .Values.version "8.0.1.15" -}}
  {{ $imagePathName }}/server:hcl-8.0.1.15.1190120
{{- else if eq .Values.version "8.0.1.14" -}}
  {{ $imagePathName }}/server:hcl-8.0.1.14.1189772
{{- else if eq .Values.version "8.0.1.13" -}}
  {{ $imagePathName }}/server:hcl-8.0.1.13.1186683
{{- else if eq .Values.version "8.0.1.12" -}}
  {{ $imagePathName }}/server:hcl-8.0.1.12.1185341
{{- else if eq .Values.version "8.0.1.11" -}}
  {{ $imagePathName }}/server:hcl-8.0.1.11.1182895
{{- else if eq .Values.version "8.0.1.10" -}}
  {{ $imagePathName }}/server:hcl-8.0.1.10.1181510
{{- else if eq .Values.version "8.0.1.9" -}}
  {{ $imagePathName }}/server:hcl-8.0.1.9.1179608
{{- else if eq .Values.version "8.0.1.8" -}}
  {{ $imagePathName }}/server:hcl-8.0.1.8.1178610
{{- else if eq .Values.version "8.0.1.7" -}}
  {{ $imagePathName }}/server:hcl-8.0.1.7.1177140
{{- else if eq .Values.version "7.3.2.20" -}}
  {{ $imagePathName }}/server:hcl-7.3.2.20.1190118
{{- else if eq .Values.version "7.3.2.19" -}}
  {{ $imagePathName }}/server:hcl-7.3.2.19.1189782
{{- else if eq .Values.version "7.3.2.18" -}}
  {{ $imagePathName }}/server:hcl-7.3.2.18.1186687
{{- else if eq .Values.version "7.3.2.17" -}}
  {{ $imagePathName }}/server:hcl-7.3.2.17.1184759
{{- else if eq .Values.version "7.3.2.16" -}}
  {{ $imagePathName }}/server:hcl-7.3.2.16.1182889
{{- else if eq .Values.version "7.3.2.15" -}}
  {{ $imagePathName }}/server:hcl-7.3.2.15.1181479
{{- else if eq .Values.version "7.3.2.14" -}}
  {{ $imagePathName }}/server:hcl-7.3.2.14.1179609
{{- else if eq .Values.version "7.3.2.13" -}}
  {{ $imagePathName }}/server:hcl-7.3.2.13.1178609
{{- else if eq .Values.version "7.3.2.12" -}}
  {{ $imagePathName }}/server:hcl-7.3.2.12.1178463
{{- else -}}
  {{ .Values.version }}
{{- end -}}
{{- end -}}

{{- define "{{ .Chart.Name }}.extLibConfigName" -}}
{{- if .Values.extLibVolume.configMapName -}}
  {{ .Values.extLibVolume.configMapName }}
{{- else if .Values.database.fetchDriver -}}
  {{ .Release.Name }}-extlibvolume-jdbc
{{- end -}}
{{- end -}}

{{- define "{{ .Chart.Name }}.externalImagePrefix" -}}
{{- if (.Values.global.externalImageRegistry) -}}
  {{- .Values.global.externalImageRegistry | clean -}}/
{{- end -}}
{{- end -}}
