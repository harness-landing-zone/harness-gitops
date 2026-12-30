{{/* Load each selected preset once. Component definitions are owned by the chart. */}}
{{- define "application-sets.resolveEntries" -}}
{{- $components := dict -}}
{{- if not (kindIs "slice" .Values.presets) }}{{ fail "presets must be a list" }}{{ end -}}
{{- range $file := .Values.presets -}}
  {{- if not (regexMatch "^[a-z][a-z0-9-]*$" $file) }}{{ fail "invalid preset name" }}{{ end -}}
  {{- $entries := $.Files.Get (printf "values/%s.yaml" $file) | fromYaml -}}
  {{- if or (not $entries) (hasKey $entries "Error") }}{{ fail (printf "missing or invalid preset %q" $file) }}{{ end -}}
  {{- range $key, $entry := $entries -}}
    {{- if hasKey $components $key }}{{ fail (printf "duplicate component %q" $key) }}{{ end -}}
    {{- if ne $entry.enabled false }}{{ fail (printf "%s must default to disabled" $key) }}{{ end -}}
    {{- $_ := set $components $key $entry -}}
  {{- end -}}
{{- end -}}

{{- $reserved := list "presets" "group" "memberName" "globalSelectors" "repoURL" "revision" "project" "syncPolicyAppSet" "syncPolicy" "global" -}}
{{- $resolved := dict -}}
{{- range $key, $config := .Values -}}
  {{- if has $key $reserved }}{{ continue }}{{ end -}}
  {{- if not (hasKey $components $key) }}{{ fail (printf "unknown or unselected component %q" $key) }}{{ end -}}
  {{- if not (kindIs "map" $config) }}{{ fail (printf "%s must be a map" $key) }}{{ end -}}
  {{- $entry := index $components $key -}}
  {{- $fleet := dig "matchLabels" "fleet_member" "" $.Values.globalSelectors -}}
  {{- $entry = mergeOverwrite (deepCopy $entry) (default dict (index (default dict $entry.byFleet) $fleet)) -}}
  {{- range $field, $value := $config -}}
    {{- if has $field (list "enabled" "manualSync") -}}
      {{- if not (kindIs "bool" $value) }}{{ fail (printf "%s.%s must be a boolean" $key $field) }}{{ end -}}
    {{- else if and (eq $field "tenants") (hasKey $entry "tenants") -}}
      {{- if not (kindIs "slice" $value) }}{{ fail "tenants must be a list" }}{{ end -}}
      {{- if ne (len $value) (len (uniq $value)) }}{{ fail "duplicate tenant in host key list" }}{{ end -}}
      {{- range $tenant := $value -}}
        {{- if or (not (kindIs "string" $tenant)) (not (regexMatch "^[a-z][a-z0-9]*(_[a-z0-9]+)*$" $tenant)) }}{{ fail "invalid tenant in host key list" }}{{ end -}}
      {{- end -}}
    {{- else if eq $field "selectorMatchLabels" -}}
      {{- if not (kindIs "map" $value) }}{{ fail "selectorMatchLabels must be a map" }}{{ end -}}
    {{- else -}}
      {{- fail (printf "%s.%s cannot be overridden" $key $field) -}}
    {{- end -}}
  {{- end -}}
  {{- if hasKey (default dict $config.selectorMatchLabels) "agent_placement" }}{{ fail "agent_placement belongs to the fleet selector" }}{{ end -}}
  {{- if and $entry.manualSync (hasKey $config "manualSync") (not $config.manualSync) }}{{ fail (printf "%s requires manual sync" $key) }}{{ end -}}
  {{- if $config.enabled -}}
    {{- if and (hasKey $entry "tenants") (not $config.tenants) }}{{ fail "enabled hub harness-key requires approved tenants" }}{{ end -}}
    {{- $_ := set $resolved $key (mergeOverwrite $entry $config) -}}
  {{- end -}}
{{- end -}}
{{- toYaml $resolved -}}
{{- end }}

{{/* Intersect caller, component and membership selectors. Never replace expression lists. */}}
{{- define "application-sets.selector" -}}
{{- $global := .values.globalSelectors -}}
{{- $local := default dict .entry.selector -}}
{{- $labels := dict -}}
{{- $pin := dict -}}
{{- if .values.memberName }}{{ $_ := set $pin "name" .values.memberName }}{{ end -}}
{{- range $layer := list $pin $global.matchLabels $local.matchLabels .entry.selectorMatchLabels -}}
  {{- range $key, $value := $layer -}}
    {{- if or (not (kindIs "string" $value)) (empty $value) }}{{ fail "selector labels must be nonempty strings" }}{{ end -}}
    {{- if and (hasKey $labels $key) (ne (index $labels $key) $value) }}{{ fail (printf "conflicting selector %q" $key) }}{{ end -}}
    {{- $_ := set $labels $key $value -}}
  {{- end -}}
{{- end -}}
{{- if and .entry.gitFiles .values.memberName (eq $labels.fleet_member "spoke") -}}
  {{- $_ := set $local "matchExpressions" (append (default list $local.matchExpressions) (dict "key" "tenant" "operator" "Exists")) -}}
{{- end -}}
{{- $expressions := concat (default list $global.matchExpressions) (default list $local.matchExpressions) | uniq -}}
{{- range $expr := $expressions -}}
  {{- if and (eq $expr.operator "NotIn") (hasKey $labels $expr.key) (has (index $labels $expr.key) $expr.values) }}{{ fail (printf "excluded selector %s" $expr.key) }}{{ end -}}
{{- end -}}
matchLabels:
  {{- toYaml $labels | nindent 2 }}
{{- with $expressions }}
matchExpressions:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}
