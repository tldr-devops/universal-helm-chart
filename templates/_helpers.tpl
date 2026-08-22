{{/*
Core helpers: naming, labels, namespace, validation primitives.
Naming scheme (deterministic):
  base prefix P = global.fullnameOverride || global.nameOverride || .Release.Name
  app resources:    P-<app>[-<logicalName>]
  root resources:   P-<logicalName>
Names are DNS-1123 labels; overlong names get a deterministic hash suffix.
*/}}

{{/* Chart name */}}
{{- define "uchart.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* Effective namespace for generated resources */}}
{{- define "uchart.namespace" -}}
{{- $ns := .Release.Namespace -}}
{{- if and .Values.global (hasKey .Values.global "namespace") (ne (.Values.global.namespace | toString) "") -}}
{{- .Values.global.namespace -}}
{{- else -}}
{{- $ns -}}
{{- end -}}
{{- end -}}

{{/* Base name prefix P (see header) */}}
{{- define "uchart.prefix" -}}
{{- $base := .Release.Name | toString -}}
{{- $g := default dict .Values.global -}}
{{- if $g.fullnameOverride -}}
{{- $base = $g.fullnameOverride -}}
{{- else if $g.nameOverride -}}
{{- $base = $g.nameOverride -}}
{{- end -}}
{{- $base | trimSuffix "-" -}}
{{- end -}}

{{/*
Truncate a dotted name candidate to 63 chars; append deterministic hash when truncated.
Usage: include "uchart.dnsName" (dict "name" $candidate)
*/}}
{{- define "uchart.dnsName" -}}
{{- $n := lower (replace "_" "-" .name) | trimPrefix "-" | trimSuffix "-" -}}
{{- if gt (len $n) 63 -}}
{{- $hash := sha256sum $n | trunc 8 -}}
{{- printf "%s-%s" (substr 0 54 $n) $hash -}}
{{- else -}}
{{- $n -}}
{{- end -}}
{{- end -}}

{{/*
Full name of a logical resource.
Usage: include "uchart.resourceName" (dict "root" $ "app" "api" "name" "main")
"app" may be empty for root-level shared resources.
*/}}
{{- define "uchart.resourceName" -}}
{{- $ctx := . -}}
{{- $prefix := include "uchart.prefix" $ctx.root -}}
{{- $parts := list $prefix -}}
{{- if $ctx.app -}}{{- $parts = append $parts ($ctx.app | toString) -}}{{- end -}}
{{- if $ctx.name -}}{{- $parts = append $parts ($ctx.name | toString) -}}{{- end -}}
{{- include "uchart.dnsName" (dict "name" (join "-" $parts)) -}}
{{- end -}}

{{/*
Standard labels. Usage:
include "uchart.labels" (dict "root" $ "name" <logical-name> "component" <optional>)
Extra per-resource labels come via ctx.extraLabels (merged last, wins).
*/}}
{{- define "uchart.labels" -}}
{{- $ctx := . -}}
{{- $g := default dict $ctx.root.Values.global -}}
{{- $component := default $ctx.name $ctx.component -}}
{{- $labels := dict
    "app.kubernetes.io/name" ($ctx.name | quote)
    "app.kubernetes.io/instance" ($ctx.root.Release.Name | quote)
    "app.kubernetes.io/version" (default $ctx.root.Chart.AppVersion (index ($g.labels | default dict) "app.kubernetes.io/version") | quote)
    "app.kubernetes.io/managed-by" ($ctx.root.Release.Service | quote)
    "app.kubernetes.io/component" ($component | quote)
    "app.kubernetes.io/part-of" ($ctx.root.Release.Name | quote)
-}}
{{- $labels = mergeOverwrite $labels ($g.labels | default dict) -}}
{{- $labels = mergeOverwrite $labels ($ctx.extraLabels | default dict) -}}
{{- toYaml $labels -}}
{{- end -}}

{{/*
Stable selector labels — never change across upgrades.
Do NOT add user labels here (selector immutability).
*/}}
{{- define "uchart.selectorLabels" -}}
app.kubernetes.io/name: {{ .name | quote }}
app.kubernetes.io/instance: {{ .root.Release.Name | quote }}
{{- end -}}

{{/*
Common metadata block.
Usage: include "uchart.metadata" (dict "root" $ "name" $name "component" $c
                                   "extraLabels" $l "annotations" $a)
*/}}
{{- define "uchart.metadata" -}}
name: {{ .name }}
namespace: {{ include "uchart.namespace" .root }}
labels:
  {{- include "uchart.labels" . | nindent 2 }}
{{- with .annotations }}
annotations:
  {{- toYaml . | nindent 2 }}
{{- end -}}
{{- end -}}

{{/* Fail with chart-prefixed message: include "uchart.fail" (dict "msg" "...") */}}
{{- define "uchart.fail" -}}
{{- fail (printf "universal-app: %s" .msg) -}}
{{- end -}}

{{/*
Validate an app key as DNS label segment. Usage:
include "uchart.validateAppName" (dict "root" $ "name" $key)
*/}}
{{- define "uchart.validateAppName" -}}
{{- $n := .name | toString -}}
{{- if or (eq $n "") (gt (len $n) 63)
      (ne $n (regexReplaceAll "[^a-z0-9-]" (lower $n) ""))
      (hasPrefix "-" $n) (hasSuffix "-" $n)
      (contains "--" $n) -}}
{{- include "uchart.fail" (dict "msg" (printf "invalid app key %q: must be a lowercase RFC-1123 label ([a-z0-9-], no leading/trailing/double hyphens, max 63 chars)" $n)) -}}
{{- end -}}
{{- end -}}

{{/* Validate workload type. Usage: include "uchart.validateType" (dict "type" $t "app" $k) */}}
{{- define "uchart.validateType" -}}
{{- $allowed := list "Deployment" "StatefulSet" "DaemonSet" "Job" "CronJob" "Pod" -}}
{{- if not (has .type $allowed) -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: unsupported workload type %q (allowed: %s)" .app .type (join ", " $allowed))) -}}
{{- end -}}
{{- end -}}
