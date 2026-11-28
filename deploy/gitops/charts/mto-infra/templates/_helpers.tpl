{{- define "mto-infra.labels" -}}
app.kubernetes.io/part-of: mto
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}

{{/* El host de una URL (https://auth.example.com -> auth.example.com). */}}
{{- define "mto-infra.host" -}}
{{- regexReplaceAll "^https?://([^/:]+).*$" . "${1}" -}}
{{- end -}}

{{/*
Una imagen que elige este chart (las de los operadores no pasan por aqui). En produccion (global.environment:
prod) lleva una version concreta: vacia, sin etiqueta ni digest, o con :latest, el chart no renderiza, y la
Application queda sin sincronizar en vez de desplegar lo que haya ese dia bajo una etiqueta que se mueve. En
los demas entornos, la que se le de. Recibe (dict "image" ... "value" "redis.image" "context" $).
*/}}
{{- define "mto-infra.image" -}}
{{- $image := toString (default "" .image) -}}
{{- $environment := toString (default "" (default dict .context.Values.global).environment) -}}
{{- $last := last (splitList "/" $image) -}}
{{- $fixed := and (ne $image "") (not (hasSuffix ":latest" $image)) (or (contains "@sha256:" $image) (contains ":" $last)) -}}
{{- if and (eq $environment "prod") (not $fixed) -}}
{{- fail (printf "mto-infra: en produccion %s lleva una etiqueta concreta o un digest, no latest (ahora: %q). Pongase en deploy/gitops/values/prod/infra.yaml (deploy/README.md, Promover a produccion)" .value $image) -}}
{{- end -}}
{{- required (printf "%s es obligatorio" .value) $image -}}
{{- end -}}
