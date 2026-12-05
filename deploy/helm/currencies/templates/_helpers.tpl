{{- define "currencies.labels" -}}
app.kubernetes.io/name: currencies
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end }}

{{- define "currencies.appSelector" -}}
app.kubernetes.io/name: currencies
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: app
{{- end }}

{{/* Pod settings shared by the app Deployment and the migration Job. */}}
{{- define "currencies.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 1000
runAsGroup: 1000
fsGroup: 1000
seccompProfile:
  type: RuntimeDefault
{{- end }}

{{- define "currencies.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end }}

{{- define "currencies.dbEnv" -}}
- name: POSTGRES_PRISMA_URL_FILE
  value: /var/run/secrets/db/url
{{- end }}

{{- define "currencies.dbVolume" -}}
- name: db
  csi:
    driver: secrets-store-gke.csi.k8s.io
    readOnly: true
    volumeAttributes:
      secretProviderClass: currencies-db
{{- end }}

{{- define "currencies.dbVolumeMount" -}}
- name: db
  mountPath: /var/run/secrets/db
  readOnly: true
{{- end }}

{{/*
Cloud SQL Auth Proxy as a native sidecar (init container with restartPolicy
Always): it starts and passes its startup probe before the main container
starts, and it is stopped only after the main container exits, so the app
keeps its DB connection while draining and a Job still completes.
*/}}
{{- define "currencies.cloudSqlProxy" -}}
- name: cloud-sql-proxy
  image: {{ .Values.cloudSqlProxy.image }}
  restartPolicy: Always
  args:
    - --private-ip
    - --port=5432
    - --health-check
    - --http-address=0.0.0.0
    - --http-port=9090
    - --structured-logs
    - --exit-zero-on-sigterm
    - {{ required "cloudsqlConnectionName is required" .Values.cloudsqlConnectionName }}
  ports:
    - name: proxy-health
      containerPort: 9090
  startupProbe:
    httpGet: {path: /startup, port: proxy-health}
    periodSeconds: 1
    failureThreshold: 60
  livenessProbe:
    httpGet: {path: /liveness, port: proxy-health}
    periodSeconds: 10
    timeoutSeconds: 5
    failureThreshold: 3
  resources:
    {{- toYaml .Values.resources.cloudSqlProxy | nindent 4 }}
  securityContext:
    {{- include "currencies.containerSecurityContext" . | nindent 4 }}
{{- end }}

{{/*
Points the Google API hosts the Cloud SQL Auth Proxy calls at the
private.googleapis.com range, which Private Google Access serves. The egress
NetworkPolicy allows 443 only to that range, so the pods cannot reach the rest
of the internet through Cloud NAT.
*/}}
{{- define "currencies.googleApisHosts" -}}
hostAliases:
  - ip: {{ .Values.googleApis.ip }}
    hostnames: {{ toJson .Values.googleApis.hostnames }}
{{- end }}
