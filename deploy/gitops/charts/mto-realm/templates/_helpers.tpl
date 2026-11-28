{{- define "mto-realm.labels" -}}
app.kubernetes.io/name: mto-realm
app.kubernetes.io/part-of: mto
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}

{{/*
La revision de la que se clonan los repositorios (git clone --branch: una rama o una etiqueta, no un commit).
En produccion (global.environment: prod) es una etiqueta comun a todos, la que ya paso por staging: vacia, o una rama que se mueve (master, main, HEAD), el
chart no renderiza, y la Application del realm queda sin sincronizar en vez de aplicar lo ultimo que se subio.
En los demas entornos, la que se le de.
*/}}
{{- define "mto-realm.revision" -}}
{{- $revision := toString (default "" .Values.git.revision) -}}
{{- $environment := toString (default "" (default dict .Values.global).environment) -}}
{{- if and (eq $environment "prod") (has $revision (list "" "master" "main" "HEAD")) -}}
{{- fail (printf "mto-realm: en produccion git.revision es obligatoria y no puede ser una rama que se mueve (ahora: %q). Pongase la etiqueta, comun a los repositorios, que ya paso por staging en deploy/gitops/values/prod/realm.yaml (deploy/README.md, Promover a produccion)" $revision) -}}
{{- end -}}
{{- required "git.revision es obligatoria" $revision -}}
{{- end -}}

{{/*
Una imagen que elige este chart (las de los operadores no pasan por aqui). En produccion (global.environment:
prod) lleva una version concreta: vacia, sin etiqueta ni digest, o con :latest, el chart no renderiza, y la
Application queda sin sincronizar en vez de desplegar lo que haya ese dia bajo una etiqueta que se mueve. En
los demas entornos, la que se le de. Recibe (dict "image" ... "value" "redis.image" "context" $).
*/}}
{{- define "mto-realm.image" -}}
{{- $image := toString (default "" .image) -}}
{{- $environment := toString (default "" (default dict .context.Values.global).environment) -}}
{{- $last := last (splitList "/" $image) -}}
{{- $fixed := and (ne $image "") (not (hasSuffix ":latest" $image)) (or (contains "@sha256:" $image) (contains ":" $last)) -}}
{{- if and (eq $environment "prod") (not $fixed) -}}
{{- fail (printf "mto-realm: en produccion %s lleva una etiqueta concreta o un digest, no latest (ahora: %q). Pongase en deploy/gitops/values/prod/realm.yaml (deploy/README.md, Promover a produccion)" .value $image) -}}
{{- end -}}
{{- required (printf "%s es obligatorio" .value) $image -}}
{{- end -}}

{{/* El pod que clona los repositorios en /work/repos: comun al Job que aplica y al que comprueba. */}}
{{- define "mto-realm.clone" -}}
- name: clone
  image: {{ include "mto-realm.image" (dict "image" .Values.images.python "value" "images.python" "context" .) }}
  securityContext:
    allowPrivilegeEscalation: false
    capabilities:
      drop: ["ALL"]
  env:
    - name: HOME
      value: /work
    - name: GIT_BASE_URL
      value: {{ .Values.git.baseUrl | quote }}
    - name: GIT_REVISION
      value: {{ include "mto-realm.revision" . | quote }}
    - name: GIT_REPOSITORIES
      value: {{ join " " .Values.git.repositories | quote }}
    {{- with .Values.git.tokenSecret }}
    - name: GIT_TOKEN
      valueFrom:
        secretKeyRef:
          name: {{ . }}
          key: token
          # Sin el Secret (repositorios publicos) la variable no existe y se clona sin credenciales.
          optional: true
    {{- end }}
  command:
    - /bin/bash
    - -ec
    - |
      # El token, si hay, por un credential helper: nunca en la URL, que acabaria en el log de git.
      if [ -n "${GIT_TOKEN:-}" ]; then
        git config --global credential.helper '!f() { echo username=x-access-token; echo "password=${GIT_TOKEN}"; }; f'
      fi
      mkdir -p /work/repos
      for repo in ${GIT_REPOSITORIES}; do
        git clone --quiet --depth 1 --branch "${GIT_REVISION}" "${GIT_BASE_URL}/${repo}.git" "/work/repos/${repo}"
      done
  resources:
    {{- toYaml .Values.resources | nindent 4 }}
  volumeMounts:
    - name: work
      mountPath: /work
{{- end -}}

{{- define "mto-realm.podSecurity" -}}
securityContext:
  runAsNonRoot: true
  seccompProfile:
    type: RuntimeDefault
{{- end -}}

{{- define "mto-realm.adminEnv" -}}
- name: KC_BOOTSTRAP_ADMIN_USERNAME
  valueFrom:
    secretKeyRef:
      name: {{ .Values.keycloak.adminSecret }}
      key: username
- name: KC_BOOTSTRAP_ADMIN_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ .Values.keycloak.adminSecret }}
      key: password
{{- end -}}
