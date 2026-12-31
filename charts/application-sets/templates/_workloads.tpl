{{- /* A spoke generates one Application per workload in a fixed team project. Sync is manual unless manualSync is false. */ -}}
{{- define "application-sets.workloads" -}}
{{- $set := .set }}
{{- $project := required (printf "%s requires a team project" .name) $set.project }}
{{- if not (regexMatch "^team-[a-z0-9]+(-[a-z0-9]+)*$" $project) }}
{{- fail "workload projects must be team projects" }}
{{- end }}
{{- if or $set.selector $set.gitFiles $set.sources $set.chartName $set.path $set.destination }}
{{- fail "workloads cannot be combined with a cluster selector, another source or a destination" }}
{{- end }}
{{- if not (kindIs "slice" $set.workloads) }}{{ fail "workloads must be a list" }}{{ end }}
{{- if not (regexMatch "^https://[a-zA-Z0-9.-]+/[a-zA-Z0-9_./-]+$" .values.repoURL) }}
{{- fail "workloads require an HTTPS repository URL without credentials" }}
{{- end }}
{{- $name := printf "%s%s" .values.namePrefix .name }}
{{- if or (not (hasPrefix (printf "%s-" $project) $name)) (not (regexMatch "^team-[a-z0-9]+(-[a-z0-9]+)*$" $name)) }}
{{- fail "the ApplicationSet name must start with its team project and a hyphen" }}
{{- end }}
{{- $seen := dict }}
{{- range $workload := $set.workloads }}
{{- $app := required "each workload requires a name" $workload.name }}
{{- $ns := required "each workload requires a namespace" $workload.namespace }}
{{- $path := required "each workload requires a path" $workload.path }}
{{- if or (hasKey $seen $app) (not (regexMatch "^[a-z0-9]+(-[a-z0-9]+)*$" $app)) }}
{{- fail (printf "invalid or duplicate workload %q" $app) }}
{{- end }}
{{- $_ := set $seen $app true }}
{{- if or (gt (len $ns) 63) (not (hasPrefix (printf "%s-" $project) $ns)) (not (regexMatch "^team-[a-z0-9]+(-[a-z0-9]+)*$" $ns)) }}
{{- fail (printf "%s is outside the %s namespace prefix" $ns $project) }}
{{- end }}
{{- if or (hasPrefix "/" $path) (ne (clean $path) $path) (has ".." (splitList "/" $path)) }}
{{- fail "workload paths must be relative to the repository" }}
{{- end }}
{{- end }}

---
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: {{ $name | quote }}
  labels:
    group: {{ .group | quote }}
spec:
  goTemplate: true
  goTemplateOptions: ["missingkey=error"]
  syncPolicy:
    {{- toYaml .values.syncPolicyAppSet | nindent 4 }}
  generators:
    - list:
        elements: {{ toJson $set.workloads }}
  template:
    metadata:
      name: {{ printf "%s-{{ .name }}" $name | quote }}
    spec:
      project: {{ $project | quote }}
      source:
        repoURL: {{ .values.repoURL | quote }}
        targetRevision: {{ .values.revision | quote }}
        path: '{{ "{{ .path }}" }}'
      destination:
        server: https://kubernetes.default.svc.cluster.local
        namespace: '{{ "{{ .namespace }}" }}'
      {{- if and (hasKey $set "manualSync") (not $set.manualSync) }}
      syncPolicy:
        {{- toYaml .values.syncPolicy | nindent 8 }}
      {{- end }}
{{- end }}
