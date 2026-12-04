{{- define "multitier.fullname" -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 40 | trimSuffix "-" -}}
{{- end -}}

{{- define "multitier.labels" -}}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
app.kubernetes.io/part-of: {{ .Chart.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* usage: include "multitier.selector" (dict "root" . "component" "backend") */}}
{{- define "multitier.selector" -}}
app.kubernetes.io/name: {{ .root.Chart.Name }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{- define "multitier.secretName" -}}
{{- if .Values.secrets.existingSecret -}}
{{- .Values.secrets.existingSecret -}}
{{- else -}}
{{- include "multitier.fullname" . }}-secret
{{- end -}}
{{- end -}}

{{- define "multitier.dbHost" -}}
{{- if .Values.backend.dbHost -}}
{{- .Values.backend.dbHost -}}
{{- else -}}
{{- include "multitier.fullname" . }}-postgres
{{- end -}}
{{- end -}}
