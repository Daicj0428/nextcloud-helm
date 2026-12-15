{{/*
基础命名规则
*/}}
{{- define "nextcloud.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
完整资源名前缀：release 名已包含 chart 名时直接使用 release 名
*/}}
{{- define "nextcloud.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "nextcloud.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
通用标签
*/}}
{{- define "nextcloud.labels" -}}
helm.sh/chart: {{ include "nextcloud.chart" . }}
{{ include "nextcloud.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- with .Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{/*
选择器标签（不可随意变更，否则会破坏 Service/Deployment 的选择关系）
*/}}
{{- define "nextcloud.selectorLabels" -}}
app.kubernetes.io/name: {{ include "nextcloud.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
组件名：<fullname>-<component>
用法：include "nextcloud.componentName" (list . "mysql-master")
*/}}
{{- define "nextcloud.componentName" -}}
{{- $ctx := index . 0 -}}
{{- $component := index . 1 -}}
{{- printf "%s-%s" (include "nextcloud.fullname" $ctx) $component | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{/*
镜像引用：支持 digest 优先
用法：include "nextcloud.image" .Values.nextcloud.image
*/}}
{{- define "nextcloud.image" -}}
{{- if .digest -}}
{{- printf "%s@%s" .repository .digest -}}
{{- else -}}
{{- printf "%s:%s" .repository (.tag | toString) -}}
{{- end -}}
{{- end }}

{{/*
PVC 使用的 StorageClass：组件级 > 全局 > 空（使用集群默认）
用法：include "nextcloud.storageClassName" (dict "ctx" . "persistence" .Values.x.persistence)
*/}}
{{- define "nextcloud.storageClassName" -}}
{{- $p := .persistence -}}
{{- if $p.storageClassName -}}
{{- $p.storageClassName -}}
{{- else -}}
{{- .ctx.Values.storageClassName -}}
{{- end -}}
{{- end }}

{{/*
NFS Provisioner 的 ServiceAccount
*/}}
{{- define "nextcloud.nfs.name" -}}
{{- include "nextcloud.componentName" (list . .Values.nfsProvisioner.name) -}}
{{- end }}

{{- define "nextcloud.nfs.serviceAccountName" -}}
{{- if .Values.nfsProvisioner.serviceAccount.name -}}
{{- .Values.nfsProvisioner.serviceAccount.name -}}
{{- else -}}
{{- include "nextcloud.nfs.name" . -}}
{{- end -}}
{{- end }}

{{/*
MySQL 相关名称
*/}}
{{- define "nextcloud.mysql.secretName" -}}
{{- if .Values.mysql.auth.existingSecret -}}
{{- .Values.mysql.auth.existingSecret -}}
{{- else -}}
{{- include "nextcloud.componentName" (list . "mysql") -}}
{{- end -}}
{{- end }}

{{- define "nextcloud.mysql.masterService" -}}
{{- include "nextcloud.componentName" (list . "mysql-master") -}}
{{- end }}

{{- define "nextcloud.mysql.slaveService" -}}
{{- include "nextcloud.componentName" (list . "mysql-slave") -}}
{{- end }}

{{/*
Redis 名称
*/}}
{{- define "nextcloud.redis.name" -}}
{{- include "nextcloud.componentName" (list . "redis") -}}
{{- end }}

{{/*
Nextcloud 应用与 PVC 名称
*/}}
{{- define "nextcloud.pvcName" -}}
{{- if .Values.nextcloud.persistence.existingClaim -}}
{{- .Values.nextcloud.persistence.existingClaim -}}
{{- else -}}
{{- include "nextcloud.componentName" (list . "pvc") -}}
{{- end -}}
{{- end }}
