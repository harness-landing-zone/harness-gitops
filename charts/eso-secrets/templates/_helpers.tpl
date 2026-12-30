{{- define "eso-secrets.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "eso-secrets.validateMode" -}}
{{- if not (has .Values.mode (list "cluster-registration" "harness-key" "remote-destination")) -}}
{{- fail (printf "mode %q must be cluster-registration, harness-key or remote-destination" .Values.mode) -}}
{{- end -}}
{{- end }}

{{- define "eso-secrets.validateCluster" -}}
{{- $dns := "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" -}}
{{- $name := required "cluster.name is required" .Values.cluster.name -}}
{{- if or (gt (len $name) 40) (not (regexMatch $dns $name)) -}}
{{- fail (printf "cluster.name %q must be a DNS-1123 label (max 40 chars)" $name) -}}
{{- end -}}
{{- if has $name (list "hub-cluster" "in-cluster") -}}
{{- fail (printf "cluster.name %q is reserved by the hub" $name) -}}
{{- end -}}
{{- end }}

{{- define "eso-secrets.validateTenant" -}}
{{- $tenantRe := "^[a-z][a-z0-9]*(_[a-z0-9]+)*$" -}}
{{- with .Values.tenant -}}
{{- if not (regexMatch $tenantRe .) -}}
{{- fail (printf "tenant %q must start with a lowercase letter and use only lowercase letters, digits and underscores" .) -}}
{{- end -}}
{{- end -}}
{{- end }}

{{- define "eso-secrets.validateEnvironment" -}}
{{- $dns := "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" -}}
{{- with .Values.environment -}}
{{- if not (regexMatch $dns .) -}}
{{- fail (printf "environment %q must be a DNS-1123 label" .) -}}
{{- end -}}
{{- end -}}
{{- end }}
