{{/*
Chart name
*/}}
{{- define "wiki-platform.name" -}}
{{- .Chart.Name -}}
{{- end }}

{{/*
Application name
*/}}
{{- define "wiki-platform.fullname" -}}
{{- .Release.Name -}}
{{- end }}

{{/*
Chart name and version
*/}}
{{- define "wiki-platform.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "wiki-platform.labels" -}}
helm.sh/chart: {{ include "wiki-platform.chart" . }}
{{ include "wiki-platform.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "wiki-platform.selectorLabels" -}}
app.kubernetes.io/name: {{ include "wiki-platform.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}