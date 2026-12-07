{{- /*
=====================================================================================================
_helpers.tpl – small REUSABLE snippets ("named templates") used by the other templates.
=====================================================================================================
Files starting with "_" do NOT create Kubernetes objects; they only hold helpers.

Template language cheat sheet:
  {{ .Values.x }}         a value from values.yaml
  {{ .Release.Name }}     the release name from "helm install <name>"   (e.g. student-helm)
  {{ .Release.Namespace }} the namespace from "-n <ns>"                  (e.g. om)
  {{ .Chart.Name }}       from Chart.yaml                               (student-app)
  {{- ... -}}             the "-" removes spaces/new lines on that side (keeps the YAML tidy)
  define "x" / include "x" .   define a snippet / paste it somewhere
  | trunc 63 | trimSuffix "-"   Kubernetes names may be max 63 characters
*/ -}}

{{/* Chart name (or nameOverride) → used in the label app.kubernetes.io/name */}}
{{- define "student-app.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/* Object name: fullnameOverride, else the release name (student-helm) */}}
{{- define "student-app.fullname" -}}
{{- default .Release.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
SELECTOR labels = the labels the Service and the Deployment use to FIND the pods.
They must never change after the first install (Kubernetes does not allow changing a Deployment selector).
Note: NOT "app: web" – that would make the existing Service "web" (kubectl setup) send traffic to these pods too.
*/}}
{{- define "student-app.selectorLabels" -}}
app.kubernetes.io/name: {{ include "student-app.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
WEB selector labels = the release labels + component: web.
Needed because the Postgres pod (templates/postgres.yaml) has the same release labels: without "component",
the web Service would also send visitors to the database pod.
*/}}
{{- define "student-app.webSelectorLabels" -}}
{{ include "student-app.selectorLabels" . }}
app.kubernetes.io/component: web
{{- end }}

{{/* POSTGRES selector labels = the release labels + component: postgres */}}
{{- define "student-app.dbSelectorLabels" -}}
{{ include "student-app.selectorLabels" . }}
app.kubernetes.io/component: postgres
{{- end }}

{{/* DB host: our own Postgres Service "<release>-postgres" when postgres.enabled, else database.host */}}
{{- define "student-app.dbHost" -}}
{{- if .Values.postgres.enabled }}
{{- printf "%s-postgres" (include "student-app.fullname" .) }}
{{- else }}
{{- .Values.database.host }}
{{- end }}
{{- end }}

{{/* ALL labels = selector labels + information labels (who made it, which version) */}}
{{- define "student-app.labels" -}}
{{ include "student-app.selectorLabels" . }}
app.kubernetes.io/version: {{ include "student-app.imageTag" . | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end }}

{{/* Image tag: values.yaml image.tag, or appVersion from Chart.yaml when it is empty */}}
{{- define "student-app.imageTag" -}}
{{- default .Chart.AppVersion .Values.image.tag }}
{{- end }}
