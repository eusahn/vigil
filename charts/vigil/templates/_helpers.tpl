{{/*
DB egress allow rule, shared by the api and operator NetworkPolicies.
Local: the in-cluster vigil-db pod. EKS: postgres.externalCidr (the VPC, where
RDS lives). Keeps the two policies in sync from one definition.
*/}}
{{- define "vigil.dbEgress" -}}
{{- if .Values.postgres.enabled }}
- to:
    - podSelector:
        matchLabels:
          app: vigil-db
  ports:
    - protocol: TCP
      port: 5432
{{- else if .Values.postgres.externalCidr }}
- to:
    - ipBlock:
        cidr: {{ .Values.postgres.externalCidr }}
  ports:
    - protocol: TCP
      port: 5432
{{- end }}
{{- end -}}
