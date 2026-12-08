{{- /*
=====================================================================================================
_helpers.tpl – small REUSABLE snippets ("named templates") used by the other templates.
=====================================================================================================
Files starting with "_" do NOT create Kubernetes objects; they only hold helpers.
Comments in this file use the Helm comment form (slash-star … star-slash inside the braces), NOT "#":
this file is not YAML, and a "#" line here would be pasted into the output.
Each comment line below starts with a "-" inside the braces: it removes the new line before it,
so the comments add NOTHING to what the snippet outputs.

Template language cheat sheet:
  {{ .Values.x }}         a value from values.yaml
  {{ .Release.Name }}     the release name from "helm install <name>"   (student-app)
  {{ .Release.Namespace }} the namespace from "-n <ns>"                  (dev or prod)
  {{ .Chart.Name }}       from Chart.yaml                               (student-app)
  {{- ... -}}             the "-" removes spaces/new lines on that side (keeps the YAML tidy)
  define "x" / include "x" .   define a snippet / paste it somewhere
  | trunc 63 | trimSuffix "-"   Kubernetes names may be max 63 characters; cut, and drop a "-" left at the end
*/ -}}

{{/* ---------- student-app.name: chart name (or nameOverride) → used in the label app.kubernetes.io/name ---------- */}}
{{- define "student-app.name" -}}
{{- /* nameOverride if it is set, else the chart name "student-app"; max 63 characters, no "-" at the end */}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- /* end of the snippet */}}
{{- end }}

{{/* ---------- student-app.fullname: the NAME of most objects (Deployment, Service, HPA, Ingress) ---------- */}}
{{- define "student-app.fullname" -}}
{{- /* fullnameOverride if it is set, else the release name "student-app"; max 63 characters */}}
{{- default .Release.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- /* end of the snippet */}}
{{- end }}

{{/*
---------- student-app.selectorLabels ----------
SELECTOR labels = the labels the Service and the Deployment use to FIND the pods.
They must never change after the first install (Kubernetes does not allow changing a Deployment selector).
Note: NOT "app: web" – that would make the existing Service "web" (kubectl setup) send traffic to these pods too.
*/}}
{{- define "student-app.selectorLabels" -}}
{{- /* label 1: which app → student-app */}}
app.kubernetes.io/name: {{ include "student-app.name" . }}
{{- /* label 2: which release → student-app (keeps two installs of the chart apart) */}}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- /* end of the snippet */}}
{{- end }}

{{/*
---------- student-app.webSelectorLabels ----------
WEB selector labels = the release labels + component: web.
Needed because the Postgres and pdf-uploader pods have the same release labels: without "component",
the web Service would also send visitors to them.
*/}}
{{- define "student-app.webSelectorLabels" -}}
{{- /* paste label 1 + label 2 from student-app.selectorLabels */}}
{{ include "student-app.selectorLabels" . }}
{{- /* label 3: the WEB part */}}
app.kubernetes.io/component: web
{{- /* end of the snippet */}}
{{- end }}

{{/* ---------- student-app.dbSelectorLabels: the release labels + component: postgres (templates/postgres.yaml) ---------- */}}
{{- define "student-app.dbSelectorLabels" -}}
{{- /* paste label 1 + label 2 */}}
{{ include "student-app.selectorLabels" . }}
{{- /* label 3: the DATABASE part */}}
app.kubernetes.io/component: postgres
{{- /* end of the snippet */}}
{{- end }}

{{/* ---------- student-app.pdfSelectorLabels: the release labels + component: pdf-uploader (templates/pdf-uploader.yaml) ---------- */}}
{{- define "student-app.pdfSelectorLabels" -}}
{{- /* paste label 1 + label 2 */}}
{{ include "student-app.selectorLabels" . }}
{{- /* label 3: the PDF UPLOADER part */}}
app.kubernetes.io/component: pdf-uploader
{{- /* end of the snippet */}}
{{- end }}

{{/* ---------- student-app.pdfName: "<release>-pdf-uploader" – also the ServiceAccount name the IAM role trusts ---------- */}}
{{- define "student-app.pdfName" -}}
{{- /* printf glues the text: fullname + "-pdf-uploader" → student-app-pdf-uploader; max 63 characters */}}
{{- printf "%s-pdf-uploader" (include "student-app.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- /* end of the snippet */}}
{{- end }}

{{/* ---------- student-app.pdfImageTag: tag of the uploader image ---------- */}}
{{- define "student-app.pdfImageTag" -}}
{{- /* pdfUploader.image.tag if set (e.g. 1.0), else the SAME tag as the web app (the pipeline builds both) */}}
{{- default (include "student-app.imageTag" .) .Values.pdfUploader.image.tag }}
{{- /* end of the snippet */}}
{{- end }}

{{/* ---------- student-app.dbHost: where the web app finds the database (DB_HOST) ---------- */}}
{{- define "student-app.dbHost" -}}
{{- /* own Postgres in this namespace? (postgres.enabled = true in dev.yaml and prod.yaml) */}}
{{- if .Values.postgres.enabled }}
{{- /* yes → our own Service "<release>-postgres" = student-app-postgres */}}
{{- printf "%s-postgres" (include "student-app.fullname" .) }}
{{- /* no → */}}
{{- else }}
{{- /* use the host written in values.yaml database.host ("postgres" in namespace om) */}}
{{- .Values.database.host }}
{{- /* end of the if */}}
{{- end }}
{{- /* end of the snippet */}}
{{- end }}

{{/* ---------- student-app.labels: ALL labels = selector labels + information labels (who made it, which version) ---------- */}}
{{- define "student-app.labels" -}}
{{- /* paste label 1 + label 2 (name + instance) */}}
{{ include "student-app.selectorLabels" . }}
{{- /* which app version (the image tag), in quotes because a tag like 1.0 would otherwise be a number */}}
app.kubernetes.io/version: {{ include "student-app.imageTag" . | quote }}
{{- /* who manages this object → "Helm" */}}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- /* chart name + chart version → student-app-0.2.0 */}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- /* end of the snippet */}}
{{- end }}

{{/* ---------- student-app.imageTag: tag of the web app image ---------- */}}
{{- define "student-app.imageTag" -}}
{{- /* image.tag if set (the pipeline sets helm-<sha7>), else appVersion "1.0" from Chart.yaml */}}
{{- default .Chart.AppVersion .Values.image.tag }}
{{- /* end of the snippet */}}
{{- end }}
