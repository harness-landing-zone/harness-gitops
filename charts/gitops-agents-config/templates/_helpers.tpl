{{- /* Only literal names are valid. Argo CD treats wildcard destinations as broad grants. */ -}}
{{- define "agent-config.checkName" -}}
{{- if or (not (kindIs "string" .)) (gt (len .) 63) (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" .)) -}}
  {{- fail (printf "expected a DNS label, got %v" .) -}}
{{- end -}}
{{- end -}}
