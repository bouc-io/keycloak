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
Admin credentials for kcadm.sh, read from the ESO-managed admin Secret.
*/}}
{{- define "keycloak-chart.adminEnv" -}}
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
