{{/* Имя релиза для ресурсов: <релиз>-kitsulan или просто <релиз>, если в нём уже есть kitsulan. */}}
{{- define "kitsulan.fullname" -}}
{{- if contains .Chart.Name .Release.Name -}}
{{- .Release.Name | trunc 50 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 50 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "kitsulan.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
app.kubernetes.io/name: kitsulan
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* Метки выбора компонента: (dict "ctx" $ "component" "core"). */}}
{{- define "kitsulan.selector" -}}
app.kubernetes.io/name: kitsulan
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{- define "kitsulan.componentLabels" -}}
{{ include "kitsulan.labels" .ctx }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/* Образ: (dict "ctx" $ "repository" "kitsulan-core"). */}}
{{- define "kitsulan.image" -}}
{{- $registry := .ctx.Values.image.registry -}}
{{- $tag := .ctx.Values.image.tag | default .ctx.Chart.AppVersion -}}
{{- if $registry -}}
{{- printf "%s/%s:%s" (trimSuffix "/" $registry) .repository $tag -}}
{{- else -}}
{{- printf "%s:%s" .repository $tag -}}
{{- end -}}
{{- end -}}

{{/* Полное имя службы: (dict "ctx" $ "name" "core"). */}}
{{- define "kitsulan.serviceHost" -}}
{{- printf "%s-%s.%s.svc.%s" (include "kitsulan.fullname" .ctx) .name .ctx.Release.Namespace .ctx.Values.clusterDomain -}}
{{- end -}}

{{- define "kitsulan.publicUrl" -}}
{{- $host := required "host — имя сервера (https://<host>)" .Values.host -}}
{{- .Values.publicUrl | default (printf "https://%s" $host) | trimSuffix "/" -}}
{{- end -}}

{{- define "kitsulan.secretName" -}}
{{- .Values.secrets.existingSecret | default (printf "%s-secrets" (include "kitsulan.fullname" .)) -}}
{{- end -}}

{{- define "kitsulan.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- .Values.serviceAccount.name | default (include "kitsulan.fullname" .) -}}
{{- else -}}
{{- .Values.serviceAccount.name | default "default" -}}
{{- end -}}
{{- end -}}

{{/*
База: адрес, Secret и ключи владельца и рабочей роли. Встроенный Postgres — Secret чарта, внешний —
existingSecret из externalDatabase.
*/}}
{{- define "kitsulan.dbHost" -}}
{{- if .Values.postgresql.enabled -}}
{{- include "kitsulan.serviceHost" (dict "ctx" . "name" "postgres") -}}
{{- else -}}
{{- required "externalDatabase.host — адрес Postgres (или postgresql.enabled=true)" .Values.externalDatabase.host -}}
{{- end -}}
{{- end -}}

{{- define "kitsulan.dbPort" -}}
{{- if .Values.postgresql.enabled -}}5432{{- else -}}{{ .Values.externalDatabase.port }}{{- end -}}
{{- end -}}

{{- define "kitsulan.dbName" -}}
{{- if .Values.postgresql.enabled -}}kitsulan{{- else -}}{{ .Values.externalDatabase.database }}{{- end -}}
{{- end -}}

{{/*
Переменные базы (Kubernetes подставляет $(…) из переменных выше): рабочая роль kitsulan_app — ядру
(DATABASE_URL), владелец — только миграциям (MIGRATION_DATABASE_URL, Р314).
*/}}
{{- define "kitsulan.dbAppEnv" -}}
{{- $db := .Values.externalDatabase -}}
{{- if .Values.postgresql.enabled -}}
- name: DB_APP_USER
  value: kitsulan_app
- name: DB_APP_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "kitsulan.fullname" . }}-postgres
      key: app-password
{{- else -}}
- name: DB_APP_USER
  valueFrom:
    secretKeyRef:
      name: {{ required "externalDatabase.app.existingSecret — Secret рабочей роли kitsulan_app" $db.app.existingSecret }}
      key: {{ $db.app.usernameKey }}
- name: DB_APP_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ $db.app.existingSecret }}
      key: {{ $db.app.passwordKey }}
{{- end }}
- name: DATABASE_URL
  value: "ecto://$(DB_APP_USER):$(DB_APP_PASSWORD)@{{ include "kitsulan.dbHost" . }}:{{ include "kitsulan.dbPort" . }}/{{ include "kitsulan.dbName" . }}"
{{- end -}}

{{- define "kitsulan.dbOwnerEnv" -}}
{{- $db := .Values.externalDatabase -}}
{{- if .Values.postgresql.enabled -}}
- name: DB_OWNER_USER
  value: kitsulan
- name: DB_OWNER_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "kitsulan.fullname" . }}-postgres
      key: owner-password
{{- else -}}
- name: DB_OWNER_USER
  valueFrom:
    secretKeyRef:
      name: {{ required "externalDatabase.owner.existingSecret — Secret владельца базы" $db.owner.existingSecret }}
      key: {{ $db.owner.usernameKey }}
- name: DB_OWNER_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ $db.owner.existingSecret }}
      key: {{ $db.owner.passwordKey }}
{{- end }}
- name: MIGRATION_DATABASE_URL
  value: "ecto://$(DB_OWNER_USER):$(DB_OWNER_PASSWORD)@{{ include "kitsulan.dbHost" . }}:{{ include "kitsulan.dbPort" . }}/{{ include "kitsulan.dbName" . }}"
{{- end -}}

{{/* Источники страниц: сам сервер, extraOrigins и окна приложения Tauri (Р330). */}}
{{- define "kitsulan.origins" -}}
{{- $origins := list (include "kitsulan.publicUrl" .) -}}
{{- range (splitList "," .Values.extraOrigins) -}}
{{- if (trim .) -}}{{- $origins = append $origins (trim .) -}}{{- end -}}
{{- end -}}
{{- join "," $origins -}}
{{- end -}}
