{{- define "agent-tenancy.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "agent-tenancy.validateURL" -}}
{{- $url := . -}}
{{- if or (contains "*" $url) (contains "?" $url) (contains "[" $url) (hasPrefix "!" $url) -}}
{{- fail (printf "sourceRepo %q must be an exact URL without wildcard patterns" $url) -}}
{{- end -}}
{{- if not (regexMatch "^https://[a-zA-Z0-9.-]+(:[0-9]+)?/[a-zA-Z0-9_./-]+$" $url) -}}
{{- fail (printf "repository URL %q must be an HTTPS URL without credentials" $url) -}}
{{- end -}}
{{- end }}

{{- define "agent-tenancy.validateServer" -}}
{{- $server := . -}}
{{- if or (eq $server "*") (eq $server "https://kubernetes.default.svc") -}}
{{- fail (printf "destination server %q is forbidden; use an explicit HTTPS API server URL (e.g. https://kubernetes.default.svc.cluster.local)" $server) -}}
{{- end -}}
{{- if not (regexMatch "^https://[a-zA-Z0-9.-]+(:[0-9]+)?$" $server) -}}
{{- fail (printf "destination server %q must be an explicit HTTPS origin without a path or credentials" $server) -}}
{{- end -}}
{{- end }}

{{/* In fleet mode derive project destinations from the same grants used by the deployers. */}}
{{- define "agent-tenancy.teams" -}}
{{- $teams := deepCopy (default list .Values.teams) -}}
{{- if and .Values.hostCluster (not .Values.workloads) }}{{ fail "fleet tenancy requires workloads" }}{{ end -}}
{{- if .Values.workloads -}}
  {{- $byName := dict -}}
  {{- range $team := $teams -}}
    {{- if or (hasKey $team "destinations") (hasKey $team "namespaces") }}{{ fail "use workloads as the only namespace allocation" }}{{ end -}}
    {{- $_ := set $byName $team.name $team -}}
  {{- end -}}
  {{- $servers := dict -}}
  {{- range $cluster, $workload := .Values.workloads -}}
    {{- $server := required (printf "workloads.%s.server is required" $cluster) $workload.server -}}
    {{- if $.Values.hostCluster -}}
      {{- $local := eq $server "https://kubernetes.default.svc.cluster.local" -}}
      {{- if eq $.Values.hostCluster "hub-cluster" -}}
        {{- if or $local (eq $cluster "hub-cluster") }}{{ fail "hub tenant grants require an explicit remote spoke" }}{{ end -}}
      {{- else if or (ne $cluster $.Values.hostCluster) (not $local) -}}
        {{- fail "spoke tenancy must target its local cluster" -}}
      {{- end -}}
    {{- end -}}
    {{- if hasKey $servers $server }}{{ fail (printf "duplicate workload server %s" $server) }}{{ end -}}
    {{- $_ := set $servers $server true -}}
    {{- $assigned := dict -}}
    {{- range $grant := required (printf "workloads.%s.teams is required" $cluster) $workload.teams -}}
      {{- $team := required (printf "unknown team %s" $grant.name) (index $byName $grant.name) -}}
      {{- if hasKey $assigned $grant.name }}{{ fail (printf "duplicate team %s on %s" $grant.name $cluster) }}{{ end -}}
      {{- $_ := set $assigned $grant.name true -}}
      {{- $dest := dict "server" $server "namespaces" $grant.namespaces -}}
      {{- $_ := set $team "destinations" (append (default list $team.destinations) $dest) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- toYaml $teams -}}
{{- end }}

{{- define "agent-tenancy.validate" -}}
{{- $dns := "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" -}}
{{- $harnessId := "^[a-zA-Z_][a-zA-Z0-9_]*$" -}}
{{- $reserved := list "default" "platform" "platform-admin" "hub-admin" "kube" "hga" "spoke" "org" "argocd" "external" "openbao" "cert" "ingress" "monitoring" "fleet" -}}
{{- $teams := include "agent-tenancy.teams" . | fromYamlArray -}}
{{- $repos := default (list) .Values.repositories -}}
{{- $bprojs := default (list) .Values.bootstrapProjects -}}
{{- if and (not $teams) (not $repos) (not $bprojs) -}}
{{- fail "agent-tenancy requires at least one entry in teams, repositories, or bootstrapProjects" -}}
{{- end -}}
{{- $seenTeams := dict -}}
{{- $seenProjects := dict -}}
{{- $seenGlobalDest := dict -}}
{{- range $team := $teams -}}
{{- $_ := required "agent.name is required when configuring teams" $.Values.agent.name -}}
{{- $name := required "each team requires a name" $team.name -}}
{{- if has $name $reserved -}}
{{- fail (printf "team name %q is reserved" $name) -}}
{{- end -}}
{{- if or (gt (len $name) 40) (not (regexMatch $dns $name)) -}}
{{- fail (printf "team name %q must be a DNS-1123 label (max 40 chars)" $name) -}}
{{- end -}}
{{- if hasKey $seenTeams $name }}{{ fail (printf "duplicate team %q" $name) }}{{ end -}}
{{- $_ := set $seenTeams $name true -}}
{{- if or (eq $name $.Release.Namespace) (hasPrefix (printf "%s-" $name) $.Release.Namespace) -}}
{{- fail (printf "team %q overlaps the agent namespace %q" $name $.Release.Namespace) -}}
{{- end -}}
{{- range $other := $teams -}}
{{- if and (ne $other.name $name) (hasPrefix (printf "%s-" $other.name) $name) -}}
{{- fail (printf "team %q overlaps prefix of team %q" $name $other.name) -}}
{{- end -}}
{{- end -}}
{{- $projectId := required (printf "team %q requires harnessProjectId" $name) $team.harnessProjectId -}}
{{- if not (regexMatch $harnessId $projectId) -}}
{{- fail (printf "team %q has invalid harnessProjectId %q" $name $projectId) -}}
{{- end -}}
{{- $orgKey := default "" $team.orgId -}}
{{- if and $orgKey (not (regexMatch $harnessId $orgKey)) -}}
{{- fail (printf "team %q has invalid orgId %q" $name $orgKey) -}}
{{- end -}}
{{- $projKey := printf "%s/%s" $orgKey $projectId -}}
{{- if hasKey $seenProjects $projKey }}{{ fail (printf "duplicate Harness project mapping %q" $projKey) }}{{ end -}}
{{- $_ := set $seenProjects $projKey true -}}
{{- if or (not (kindIs "slice" $team.sourceRepos)) (not $team.sourceRepos) -}}
{{- fail (printf "team %q must list at least one exact HTTPS sourceRepo" $name) -}}
{{- end -}}
{{- range $team.sourceRepos -}}
{{- include "agent-tenancy.validateURL" . -}}
{{- end -}}
{{- if and (hasKey $team "namespaces") (hasKey $team "destinations") -}}
{{- fail "set either namespaces or destinations per team" -}}
{{- end -}}
{{- $destinations := default (list (dict "namespaces" $team.namespaces)) $team.destinations -}}
{{- if not (kindIs "slice" $destinations) -}}
{{- fail (printf "team %q must list at least one destination" $name) -}}
{{- end -}}
{{- $seenDest := dict -}}
{{- range $dest := $destinations -}}
{{- $server := default $.Values.defaultDestinationServer $dest.server -}}
{{- if not $server -}}
{{- fail (printf "team %q destination requires an explicit server URL (destinationServiceAccounts requires server)" $name) -}}
{{- end -}}
{{- include "agent-tenancy.validateServer" $server -}}
{{- if or (not (kindIs "slice" $dest.namespaces)) (not $dest.namespaces) -}}
{{- fail (printf "team %q destination %q must list at least one namespace" $name $server) -}}
{{- end -}}
{{- range $ns := $dest.namespaces -}}
{{- if or (not (kindIs "string" $ns)) (gt (len $ns) 63) (not (regexMatch $dns $ns)) -}}
{{- fail (printf "team %q has invalid namespace %q" $name $ns) -}}
{{- end -}}
{{- if eq $ns $.Release.Namespace -}}
{{- fail (printf "team %q namespace %q cannot equal the agent namespace" $name $ns) -}}
{{- end -}}
{{- if not (hasPrefix (printf "%s-" $name) $ns) -}}
{{- fail (printf "team %q namespace %q must start with %s-" $name $ns $name) -}}
{{- end -}}
{{- $dk := printf "%s|%s" $server $ns -}}
{{- if hasKey $seenDest $dk }}{{ fail (printf "team %q has duplicate destination %s" $name $dk) }}{{ end -}}
{{- if hasKey $seenGlobalDest $dk }}{{ fail (printf "destination %s is already owned by team %q" $dk (index $seenGlobalDest $dk)) }}{{ end -}}
{{- $_ := set $seenDest $dk true -}}
{{- $_ := set $seenGlobalDest $dk $name -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $seenRepos := dict -}}
{{- range $repo := $repos -}}
{{- $rname := required "each repository requires a name" $repo.name -}}
{{- if not (regexMatch $dns $rname) }}{{ fail (printf "invalid repository name %q" $rname) }}{{ end -}}
{{- if hasKey $seenRepos $rname }}{{ fail (printf "duplicate repository Secret %q" $rname) }}{{ end -}}
{{- $_ := set $seenRepos $rname true -}}
{{- $rurl := required (printf "repository %q requires a url" $rname) $repo.url -}}
{{- include "agent-tenancy.validateURL" $rurl -}}
{{- end -}}
{{- $seenBoot := dict -}}
{{- range $bp := $bprojs -}}
{{- $bname := required "each bootstrapProject requires a name" $bp.name -}}
{{- if or (has $bname (list "default" "platform-admin" "hub-admin")) (not (regexMatch $dns $bname)) -}}
{{- fail (printf "bootstrapProject name %q is invalid or reserved" $bname) -}}
{{- end -}}
{{- if or (hasKey $seenBoot $bname) (hasKey $seenTeams $bname) }}{{ fail (printf "duplicate bootstrapProject %q" $bname) }}{{ end -}}
{{- $_ := set $seenBoot $bname true -}}
{{- if or (not (kindIs "slice" $bp.sourceRepos)) (not $bp.sourceRepos) -}}
{{- fail (printf "bootstrapProject %q must list at least one exact HTTPS sourceRepo" $bname) -}}
{{- end -}}
{{- range $bp.sourceRepos -}}
{{- include "agent-tenancy.validateURL" . -}}
{{- end -}}
{{- if or (not (kindIs "slice" $bp.destinations)) (not $bp.destinations) -}}
{{- fail (printf "bootstrapProject %q must list at least one explicit destination" $bname) -}}
{{- end -}}
{{- range $d := $bp.destinations -}}
{{- if or (and $d.name $d.server) (and (not $d.name) (not $d.server)) -}}
{{- fail (printf "bootstrapProject %q destination requires name or server" $bname) -}}
{{- end -}}
{{- if $d.server }}{{ include "agent-tenancy.validateServer" $d.server }}{{ end -}}
{{- if and $d.name (or (eq $d.name "*") (not (regexMatch $dns $d.name))) -}}
{{- fail (printf "bootstrapProject %q destination name %q must be an explicit cluster name" $bname $d.name) -}}
{{- end -}}
{{- $ns := required (printf "bootstrapProject %q destination requires an explicit namespace" $bname) $d.namespace -}}
{{- if or (eq $ns "*") (not (regexMatch $dns $ns)) -}}
{{- fail (printf "bootstrapProject %q destination namespace %q must be an explicit DNS-1123 label" $bname $ns) -}}
{{- end -}}
{{- end -}}
{{- if $bp.harnessProjectId -}}
{{- $_ := required "agent.name is required when bootstrapProject sets harnessProjectId" $.Values.agent.name -}}
{{- if not (regexMatch $harnessId $bp.harnessProjectId) }}{{ fail (printf "invalid harnessProjectId in bootstrapProject %q" $bname) }}{{ end -}}
{{- if or (not $bp.orgId) (not (regexMatch $harnessId $bp.orgId)) }}{{ fail (printf "invalid orgId in bootstrapProject %q" $bname) }}{{ end -}}
{{- end -}}
{{- end -}}
{{- end }}
