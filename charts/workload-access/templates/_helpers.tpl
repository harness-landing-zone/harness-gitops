{{- define "workload-access.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "workload-access.validate" -}}
{{- $dns := "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" -}}
{{- $tenantRe := "^[a-z][a-z0-9]*(_[a-z0-9]+)*$" -}}
{{- $reserved := list "default" "platform" "platform-admin" "kube" "hga" "spoke" "org" "argocd" "external" "openbao" "cert" "ingress" "monitoring" "fleet" "gitops" -}}
{{- if not (kindIs "bool" .Values.localClusterSecret.enabled) -}}
{{- fail "localClusterSecret.enabled must be a boolean" -}}
{{- end -}}
{{- $cluster := required "cluster.name is required" .Values.cluster.name -}}
{{- if or (gt (len $cluster) 40) (not (regexMatch $dns $cluster)) -}}
{{- fail (printf "cluster.name %q must be a DNS-1123 label (max 40 chars)" $cluster) -}}
{{- end -}}
{{- $tenant := required "tenant is required" .Values.tenant -}}
{{- if not (regexMatch $tenantRe $tenant) -}}
{{- fail (printf "tenant %q must start with a lowercase letter and use only lowercase letters, digits and underscores" $tenant) -}}
{{- end -}}
{{- $env := required "environment is required" .Values.environment -}}
{{- if or (gt (len $env) 63) (not (regexMatch $dns $env)) -}}
{{- fail (printf "environment %q must be a DNS-1123 label" $env) -}}
{{- end -}}
{{- if or (not (kindIs "slice" .Values.teams)) (not .Values.teams) -}}
{{- fail "teams must list at least one approved team" -}}
{{- end -}}
{{- $seenTeams := dict -}}
{{- $seenNamespaces := dict -}}
{{- range $team := .Values.teams -}}
{{- $name := required "each team needs a name" $team.name -}}
{{- if has $name $reserved -}}
{{- fail (printf "team name %q is reserved" $name) -}}
{{- end -}}
{{- if or (gt (len $name) 40) (not (regexMatch $dns $name)) -}}
{{- fail (printf "invalid team name %q" $name) -}}
{{- end -}}
{{- if hasKey $seenTeams $name }}{{ fail (printf "duplicate team %q" $name) }}{{ end -}}
{{- $_ := set $seenTeams $name true -}}
{{- if or (eq $name $.Release.Namespace) (hasPrefix (printf "%s-" $name) $.Release.Namespace) -}}
{{- fail (printf "team %q overlaps release namespace %q" $name $.Release.Namespace) -}}
{{- end -}}
{{- range $other := $.Values.teams -}}
{{- if and (ne $other.name $name) (hasPrefix (printf "%s-" $other.name) $name) -}}
{{- fail (printf "team %q overlaps prefix of team %q" $name $other.name) -}}
{{- end -}}
{{- end -}}
{{- if or (not (kindIs "slice" $team.namespaces)) (not $team.namespaces) -}}
{{- fail (printf "team %q must list at least one namespace" $name) -}}
{{- end -}}
{{- range $ns := $team.namespaces -}}
{{- if or (not (kindIs "string" $ns)) (gt (len $ns) 63) (not (regexMatch $dns $ns)) -}}
{{- fail (printf "invalid team namespace %q" $ns) -}}
{{- end -}}
{{- if eq $ns $.Release.Namespace -}}
{{- fail (printf "team namespace %q cannot equal the release namespace %q" $ns $.Release.Namespace) -}}
{{- end -}}
{{- if hasKey $seenNamespaces $ns }}{{ fail (printf "duplicate namespace %q" $ns) }}{{ end -}}
{{- $_ := set $seenNamespaces $ns true -}}
{{- if not (hasPrefix (printf "%s-" $name) $ns) -}}
{{- fail (printf "namespace %q must start with %s-" $ns $name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}
