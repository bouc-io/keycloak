{{/*
Labels shared by everything this umbrella renders itself (the three Jobs and their RBAC).
The keycloakx and postgres subcharts label their own objects.
*/}}
{{- define "keycloak-chart.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: keycloak
{{- end }}

{{/*
In-cluster Keycloak URL the Jobs call: keycloakx's http Service, port 80. keycloakx
always names it <fullname>-http, so fullnameOverride is required.
*/}}
{{- define "keycloak-chart.url" -}}
{{- $fullname := required "keycloakx.fullnameOverride is required" .Values.keycloakx.fullnameOverride -}}
{{- printf "http://%s-http.%s.svc" $fullname .Release.Namespace -}}
{{- end }}

{{/*
The Jobs' master-realm login mode: client_credentials (the admin service account in
jobs.adminClient, the base.values.yaml default) or password (the admin user in
jobs.adminSecret). Unset means password: Flux takes the chart from the registry but the
values from the submodule copy, which can lag, and older values have neither key.
*/}}
{{- define "keycloak-chart.adminGrantType" -}}
{{- $g := .Values.jobs.adminGrantType | default "password" -}}
{{- if not (has $g (list "client_credentials" "password")) -}}
{{- fail (printf "jobs.adminGrantType must be client_credentials or password, got %q" $g) -}}
{{- end -}}
{{- $g -}}
{{- end }}

{{/*
Admin credentials for kcadm.sh, read from the ESO-managed Secret of the selected mode.
*/}}
{{- define "keycloak-chart.adminEnv" -}}
- name: KC_GRANT_TYPE
  value: {{ include "keycloak-chart.adminGrantType" . | quote }}
{{- if eq (include "keycloak-chart.adminGrantType" .) "client_credentials" }}
- name: KC_CLIENT_ID
  valueFrom:
    secretKeyRef:
      name: {{ .Values.jobs.adminClient.name }}
      key: {{ .Values.jobs.adminClient.clientIdKey }}
- name: KC_CLIENT_SECRET
  valueFrom:
    secretKeyRef:
      name: {{ .Values.jobs.adminClient.name }}
      key: {{ .Values.jobs.adminClient.clientSecretKey }}
{{- else }}
- name: KC_USER
  valueFrom:
    secretKeyRef:
      name: {{ .Values.jobs.adminSecret.name }}
      key: {{ .Values.jobs.adminSecret.usernameKey }}
- name: KC_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ .Values.jobs.adminSecret.name }}
      key: {{ .Values.jobs.adminSecret.passwordKey }}
{{- end }}
{{- end }}

{{/*
Bash function kc_login for the two kcadm.sh syncs: logs in to the master realm with the
credentials adminEnv provides. Expects KCADM, KC_SERVER_URL and KC_ADMIN_REALM to be set.
Returns kcadm's exit status, so callers can retry.
*/}}
{{- define "keycloak-chart.kcadmLogin" -}}
kc_login() {
  if [ "${KC_GRANT_TYPE}" = "client_credentials" ]; then
    ${KCADM} config credentials \
      --server "${KC_SERVER_URL}" \
      --realm "${KC_ADMIN_REALM}" \
      --client "${KC_CLIENT_ID}" \
      --secret "${KC_CLIENT_SECRET}"
  else
    ${KCADM} config credentials \
      --server "${KC_SERVER_URL}" \
      --realm "${KC_ADMIN_REALM}" \
      --user "${KC_USER}" \
      --password "${KC_PASSWORD}"
  fi
}
{{- end }}

{{/*
Hook annotations shared by the two sync Jobs. Same as under Bitnami's extraDeploy.
*/}}
{{- define "keycloak-chart.syncHookAnnotations" -}}
helm.sh/hook: post-install,post-upgrade
helm.sh/hook-weight: {{ .weight | quote }}
helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded
{{- end }}

{{/*
Security context for the official Keycloak image (uid 1000) running kcadm.sh.
*/}}
{{- define "keycloak-chart.kcadmSecurityContext" -}}
allowPrivilegeEscalation: false
runAsNonRoot: true
runAsUser: 1000
capabilities:
  drop:
    - ALL
{{- end }}

{{/*
Security context for the distroless kubectl image (its nonroot user).
*/}}
{{- define "keycloak-chart.kubectlSecurityContext" -}}
allowPrivilegeEscalation: false
runAsNonRoot: true
runAsUser: 65532
capabilities:
  drop:
    - ALL
{{- end }}
