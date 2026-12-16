{{- define "shortlink.dbEnv" -}}
- name: DB_USER
  valueFrom:
    secretKeyRef:
      name: {{ .Release.Name }}-db-app
      key: username
- name: DB_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ .Release.Name }}-db-app
      key: password
- name: DATABASE_URL
  value: "postgresql+psycopg://$(DB_USER):$(DB_PASSWORD)@{{ .Release.Name }}-db-rw:5432/shortlink"
{{- end }}
