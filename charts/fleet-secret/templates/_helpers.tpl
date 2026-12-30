{{- /* Defines shared labels and validates cluster, tenant and environment names. */ -}}
{{- define "fleet-secret.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "fleet-secret.validateCommon" -}}
{{- $dns := "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" -}}
{{- $tenantRe := "^[a-z][a-z0-9]*(_[a-z0-9]+)*$" -}}
{{- $name := required "cluster.name is required" .Values.cluster.name -}}
{{- if or (gt (len $name) 40) (not (regexMatch $dns $name)) -}}
{{- fail (printf "cluster.name %q must be a DNS-1123 label (max 40 chars)" $name) -}}
{{- end -}}
{{- if has $name (list "hub-cluster" "in-cluster") -}}
{{- fail (printf "cluster.name %q is reserved by the hub" $name) -}}
{{- end -}}
{{- with .Values.tenant -}}
{{- if not (regexMatch $tenantRe .) -}}
{{- fail (printf "tenant %q must start with a lowercase letter and use only lowercase letters, digits and underscores" .) -}}
{{- end -}}
{{- end -}}
{{- with .Values.environment -}}
{{- if not (regexMatch $dns .) -}}
{{- fail (printf "environment %q must be a DNS-1123 label" .) -}}
{{- end -}}
{{- end -}}
{{- end }}
