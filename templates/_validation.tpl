{{/*
Validation rules (plan §59). All checks run during rendering; failures abort
with a clear "universal-app: ..." message.
*/}}

{{/*
Validate an app key as DNS label segment.
*/}}
{{- define "uchart.validateAppName" -}}
{{- $n := .name | toString -}}
{{- if or (eq $n "") (gt (len $n) 63)
      (ne $n (regexReplaceAll "[^a-z0-9-]" (lower $n) ""))
      (hasPrefix "-" $n) (hasSuffix "-" $n) -}}
{{- include "uchart.fail" (dict "msg" (printf "invalid app key %q: must be a lowercase RFC-1123 label ([a-z0-9-], no leading/trailing hyphens, max 63 chars)" $n)) -}}
{{- end -}}
{{- end -}}

{{/* Validate workload type. */}}
{{- define "uchart.validateType" -}}
{{- $allowed := list "Deployment" "StatefulSet" "DaemonSet" "Job" "CronJob" "Pod" -}}
{{- if not (has .type $allowed) -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: unsupported workload type %q (allowed: %s)" .app .type (join ", " $allowed))) -}}
{{- end -}}
{{- end -}}

{{/*
Full per-app validation. Usage:
include "uchart.validateApp" (dict "root" $ "appKey" $k "cfg" $cfg "kind" $type)
*/}}
{{- define "uchart.validateApp" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- include "uchart.validateAppName" (dict "name" $ctx.appKey) -}}
{{- include "uchart.validateType" (dict "type" $ctx.kind "app" $ctx.appKey) -}}

{{- /* containers vs implicit single-container shorthand are mutually exclusive */ -}}
{{- if hasKey $cfg "containers" -}}
  {{- $cs := get $cfg "containers" -}}
  {{- if or (not (kindIs "map" $cs)) (empty $cs) -}}
    {{- include "uchart.fail" (dict "msg" (printf "apps.%s: 'containers' must be a non-empty map of named containers" $ctx.appKey)) -}}
  {{- end -}}
  {{- range $f := list "image" "command" "args" "ports" "env" "envFrom" "mounts" "resources"
                     "probes" "lifecycle" "workingDir" }}
    {{- /* note: app-level securityContext means PodSpec.securityContext (plan §12),
           so it does not conflict with explicit containers */ -}}
    {{- if hasKey $cfg $f -}}
      {{- include "uchart.fail" (dict "msg" (printf "apps.%s: ambiguous configuration - app-level container field %q cannot be combined with explicit 'containers'" $ctx.appKey $f)) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /* initContainers must be a non-empty map when present */ -}}
{{- if hasKey $cfg "initContainers" -}}
  {{- $ics := get $cfg "initContainers" -}}
  {{- if empty $ics -}}
    {{- include "uchart.fail" (dict "msg" (printf "apps.%s: 'initContainers' must be a non-empty map" $ctx.appKey)) -}}
  {{- end -}}
{{- end -}}

{{- /* implicit mode requires an image somewhere; explicit mode validated per container */ -}}
{{- if not (hasKey $cfg "containers") -}}
  {{- $img := get $cfg "image" -}}
  {{- if empty $img -}}
    {{- include "uchart.fail" (dict "msg" (printf "apps.%s: missing image (required for the implicit main container)" $ctx.appKey)) -}}
  {{- end -}}
{{- end -}}

{{- /* CronJob requires schedule */ -}}
{{- if eq $ctx.kind "CronJob" -}}
  {{- $sched := toString (default "" (get $cfg "schedule")) -}}
  {{- if eq $sched "" -}}
    {{- include "uchart.fail" (dict "msg" (printf "apps.%s: CronJob requires a 'schedule' field" $ctx.appKey)) -}}
  {{- end -}}
{{- end -}}

{{- /* restartPolicy constraints per workload kind */ -}}
{{- $rp := toString (default "" (get $cfg "restartPolicy")) -}}
{{- if ne $rp "" -}}
  {{- if eq $ctx.kind "Job" -}}
    {{- if not (has $rp (list "Never" "OnFailure")) -}}
      {{- include "uchart.fail" (dict "msg" (printf "apps.%s: Job restartPolicy must be Never|OnFailure, got %q" $ctx.appKey $rp)) -}}
    {{- end -}}
  {{- else if eq $ctx.kind "CronJob" -}}
    {{- if not (has $rp (list "Never" "OnFailure")) -}}
      {{- include "uchart.fail" (dict "msg" (printf "apps.%s: CronJob jobTemplate restartPolicy must be Never|OnFailure, got %q" $ctx.appKey $rp)) -}}
    {{- end -}}
  {{- else if eq $ctx.kind "Pod" -}}
    {{- if not (has $rp (list "Always" "OnFailure" "Never")) -}}
      {{- include "uchart.fail" (dict "msg" (printf "apps.%s: Pod restartPolicy must be Always|OnFailure|Never, got %q" $ctx.appKey $rp)) -}}
    {{- end -}}
  {{- else -}}
    {{- include "uchart.fail" (dict "msg" (printf "apps.%s: restartPolicy is not configurable for %s workloads" $ctx.appKey $ctx.kind)) -}}
  {{- end -}}
{{- end -}}
{{- end -}}
