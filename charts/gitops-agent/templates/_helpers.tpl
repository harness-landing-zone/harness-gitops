{{- define "gitops-agent.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "gitops-agent.validate" -}}
{{- $dns := "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" -}}
{{- $tenantRe := "^[a-z][a-z0-9]*(_[a-z0-9]+)*$" -}}
{{- $a := .Values.agent -}}
{{- $agentName := required "agent.name is required" $a.name -}}
{{- if or (gt (len $agentName) 40) (not (regexMatch $dns $agentName)) -}}
{{- fail (printf "agent.name %q must be a DNS-1123 label (max 40 chars)" $agentName) -}}
{{- end -}}
{{- if has $agentName (list "hub-cluster" "in-cluster" "hga-hub-agent" "hga-system") -}}
{{- fail (printf "agent.name %q is reserved by the hub" $agentName) -}}
{{- end -}}
{{- $tenant := required "tenant is required" .Values.tenant -}}
{{- if not (regexMatch $tenantRe $tenant) -}}
{{- fail (printf "tenant %q must start with a lowercase letter and use only lowercase letters, digits and underscores" $tenant) -}}
{{- end -}}
{{- $_ := required "agent.identifier is required" $a.identifier -}}
{{- $_ := required "agent.accountId is required" $a.accountId -}}
{{- if ne $a.scope "ORG" -}}
{{- fail "gitops-agent registers ORG agents only. The account agent uses gitops-helm." -}}
{{- end -}}
{{- end }}
