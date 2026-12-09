{{- define "delivery-tracking.name" -}}
{{- .Chart.Name -}}
{{- end -}}

{{- define "delivery-tracking.selectorLabels" -}}
app: {{ include "delivery-tracking.name" . }}
{{- end -}}

{{- define "delivery-tracking.labels" -}}
{{ include "delivery-tracking.selectorLabels" . }}
app.kubernetes.io/name: {{ include "delivery-tracking.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.image.tag | default .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}
