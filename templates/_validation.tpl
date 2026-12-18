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
Register a generated resource name in the collision registry and fail on
duplicates within the same kind (plan §59: conflicting definitions).
Usage: include "uchart.registerName" (dict "reg" $reg "kind" $kind
       "name" $fullName "where" $sourceDescription)
*/}}
{{- define "uchart.registerName" -}}
{{- $ctx := . -}}
{{- $key := printf "%s/%s" $ctx.kind $ctx.name -}}
{{- if hasKey $ctx.reg $key -}}
{{- include "uchart.fail" (dict "msg" (printf "name conflict: %s %q would be generated twice (%s and %s)" $ctx.kind $ctx.name (get $ctx.reg $key) $ctx.where)) -}}
{{- end -}}
{{- $_ := set $ctx.reg $key $ctx.where -}}
{{- end -}}

{{/*
Build the full name registry across every generator, catching conflicts such
as a root shared service colliding with an app's automatic service.
Usage: include "uchart.checkNameCollisions" .
*/}}
{{- define "uchart.checkNameCollisions" -}}
{{- $root := . -}}
{{- $reg := dict -}}
{{- $apps := fromYaml (include "uchart.allApps" $root) -}}
{{- range $k, $cfg := $apps }}
{{- $c := default dict $cfg }}
{{- $fullname := include "uchart.resourceName" (dict "root" $root "app" $k) }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" (default "Deployment" (get $c "type")) "name" $fullname "where" (printf "apps.%s" $k)) }}
{{- /* automatic service */ -}}
{{- $hasAuto := false }}
{{- range $pn, $pd := (get $c "ports" | default dict) }}
{{- if and (kindIs "map" $pd) (hasKey $pd "servicePort") }}{{- $hasAuto = true }}{{- end }}
{{- end }}
{{- if $hasAuto }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "Service" "name" $fullname "where" (printf "apps.%s automatic service" $k)) }}
{{- end }}
{{- range $sn, $sc := (get $c "services" | default dict) }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "Service" "name" (include "uchart.resourceName" (dict "root" $root "app" $k "name" $sn)) "where" (printf "apps.%s.services.%s" $k $sn)) }}
{{- end }}
{{- if and (eq (get $c "type") "StatefulSet") (not (hasKey $c "serviceName")) (not (hasKey (get $c "services" | default dict) "headless")) }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "Service" "name" (include "uchart.resourceName" (dict "root" $root "app" $k "name" "headless")) "where" (printf "apps.%s generated headless service" $k)) }}
{{- end }}
{{- range $cn, $cc := (get $c "configs" | default dict) }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "ConfigMap" "name" (include "uchart.resourceName" (dict "root" $root "app" $k "name" $cn)) "where" (printf "apps.%s.configs.%s" $k $cn)) }}
{{- end }}
{{- range $pn, $pc := (get $c "persistentVolumeClaims" | default dict) }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "PersistentVolumeClaim" "name" (include "uchart.resourceName" (dict "root" $root "app" $k "name" $pn)) "where" (printf "apps.%s.persistentVolumeClaims.%s" $k $pn)) }}
{{- end }}
{{- /* implicit mount PVCs */ -}}
{{- range $mn, $m := (get $c "mounts" | default dict) }}
{{- if and (hasKey ($m | default dict) "pvc") (hasKey (get $m "pvc") "size") (not (hasKey (get $m "pvc") "ref")) (not (hasKey (get $m "pvc") "name")) }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "PersistentVolumeClaim" "name" (include "uchart.resourceName" (dict "root" $root "app" $k "name" $mn)) "where" (printf "apps.%s.mounts.%s implicit pvc" $k $mn)) }}
{{- end }}
{{- end }}
{{- if hasKey $c "serviceAccount" }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "ServiceAccount" "name" $fullname "where" (printf "apps.%s.serviceAccount" $k)) }}
{{- end }}
{{- /* The public Ingress API was removed: reject any lingering 'ingress:'
       config loudly (with migration guidance) instead of silently ignoring it. */ -}}
{{- if hasKey $c "ingress" -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: 'ingress' is removed - the chart no longer renders Ingress objects; migrate to apps.%s.routes.http (Gateway API HTTPRoute) with parentRefs + backendRefs (see docs/values.md \"Traffic\")" $k $k)) -}}
{{- end -}}
{{- /* Gateway API routes: all five kinds (malformed shapes are skipped here
       and rejected with a clear message by uchart.validateRouteGroups) */ -}}
{{- $routeKinds := dict "http" "HTTPRoute" "grpc" "GRPCRoute" "tcp" "TCPRoute" "udp" "UDPRoute" "tls" "TLSRoute" -}}
{{- $routesCfg := get $c "routes" -}}
{{- if kindIs "map" $routesCfg -}}
{{- range $rk, $kindName := $routeKinds -}}
{{- $group := get $routesCfg $rk -}}
{{- if kindIs "map" $group -}}
{{- range $rn, $rc := $group -}}
{{- if ne (toString $rn) "" -}}
{{- include "uchart.registerName" (dict "reg" $reg "kind" $kindName "name" (include "uchart.resourceName" (dict "root" $root "app" $k "name" $rn)) "where" (printf "apps.%s.routes.%s.%s" $k $rk $rn)) }}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if hasKey $c "disruptionBudget" }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "PodDisruptionBudget" "name" (include "uchart.resourceName" (dict "root" $root "app" $k "name" "pdb")) "where" (printf "apps.%s.disruptionBudget" $k)) }}
{{- end }}
{{- if hasKey $c "networkPolicy" }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "NetworkPolicy" "name" (include "uchart.resourceName" (dict "root" $root "app" $k "name" "policy")) "where" (printf "apps.%s.networkPolicy" $k)) }}
{{- end }}
{{- range $pn, $pc := (get $c "networkPolicies" | default dict) }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "NetworkPolicy" "name" (include "uchart.resourceName" (dict "root" $root "app" $k "name" $pn)) "where" (printf "apps.%s.networkPolicies.%s" $k $pn)) }}
{{- end }}
{{- end }}

{{- range $rn, $rc := $root.Values.services }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "Service" "name" (include "uchart.resourceName" (dict "root" $root "name" $rn)) "where" (printf "services.%s" $rn)) }}
{{- end }}
{{- range $rn, $rc := $root.Values.configMaps }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "ConfigMap" "name" (include "uchart.resourceName" (dict "root" $root "name" $rn)) "where" (printf "configMaps.%s" $rn)) }}
{{- end }}
{{- range $rn, $rc := $root.Values.persistentVolumeClaims }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "PersistentVolumeClaim" "name" (include "uchart.resourceName" (dict "root" $root "name" $rn)) "where" (printf "persistentVolumeClaims.%s" $rn)) }}
{{- end }}
{{- range $rn, $rc := $root.Values.serviceAccounts }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "ServiceAccount" "name" (include "uchart.resourceName" (dict "root" $root "name" $rn)) "where" (printf "serviceAccounts.%s" $rn)) }}
{{- end }}
{{- /* Root-level 'ingresses:' is removed too: reject loudly with migration guidance. */ -}}
{{- if $root.Values.ingresses -}}
{{- include "uchart.fail" (dict "msg" "root 'ingresses:' is removed - the chart no longer renders Ingress objects; migrate to apps.<name>.routes.http (Gateway API HTTPRoute) with parentRefs + backendRefs (see docs/values.md \"Traffic\")") -}}
{{- end -}}
{{- range $rn, $rc := $root.Values.networkPolicies }}
{{- include "uchart.registerName" (dict "reg" $reg "kind" "NetworkPolicy" "name" (include "uchart.resourceName" (dict "root" $root "name" $rn)) "where" (printf "networkPolicies.%s" $rn)) }}
{{- end }}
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

{{- /* StatefulSet claim-template mounts use the claim-template key as their
      volumeMount name and therefore intentionally create no pod volume. */ -}}
{{- $mountSets := list (get $cfg "mounts") -}}
{{- range $cn, $cc := (get $cfg "containers" | default dict) -}}
  {{- $mountSets = append $mountSets (get $cc "mounts") -}}
{{- end -}}
{{- range $ms := $mountSets -}}
  {{- range $mn, $m := ($ms | default dict) -}}
    {{- if hasKey (default dict $m) "volumeClaimTemplate" -}}
      {{- range $source := list "pvc" "config" "secret" "emptyDir" "volume" "raw" -}}
        {{- if hasKey (default dict $m) $source -}}
          {{- include "uchart.fail" (dict "msg" (printf "apps.%s.mounts.%s.volumeClaimTemplate cannot be combined with mount source %q" $ctx.appKey $mn $source)) -}}
        {{- end -}}
      {{- end -}}
      {{- if ne $ctx.kind "StatefulSet" -}}
        {{- include "uchart.fail" (dict "msg" (printf "apps.%s.mounts.%s.volumeClaimTemplate is only valid for StatefulSet workloads" $ctx.appKey $mn)) -}}
      {{- end -}}
      {{- if ne (get (default dict $m) "volumeClaimTemplate") true -}}
        {{- include "uchart.fail" (dict "msg" (printf "apps.%s.mounts.%s.volumeClaimTemplate must be true" $ctx.appKey $mn)) -}}
      {{- end -}}
      {{- if not (hasKey (get $cfg "volumeClaimTemplates" | default dict) $mn) -}}
        {{- include "uchart.fail" (dict "msg" (printf "apps.%s.mounts.%s.volumeClaimTemplate references missing volumeClaimTemplates.%s" $ctx.appKey $mn $mn)) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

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

{{- /* autoscaling: exactly one of HPA | KEDA, never both / unknown */ -}}
{{- if hasKey $cfg "autoscaling" }}
  {{- $ast := toString (default "" (get (default dict (get $cfg "autoscaling")) "type")) }}
  {{- if not (has $ast (list "HPA" "KEDA")) }}
    {{- include "uchart.fail" (dict "msg" (printf "apps.%s: autoscaling.type must be HPA or KEDA, got %q" $ctx.appKey $ast)) }}
  {{- end }}
{{- end }}

{{- /* secret outcomes: exactly one known provider per logical secret */ -}}
{{- range $sn, $sc := (get $cfg "secrets" | default dict) }}
  {{- $providers := list "externalSecret" "sealedSecret" -}}
  {{- $found := 0 -}}
  {{- range $pr := $providers -}}{{- if hasKey ($sc | default dict) $pr -}}{{- $found = add $found 1 -}}{{- end -}}{{- end -}}
  {{- if ne $found 1 -}}
    {{- include "uchart.fail" (dict "msg" (printf "apps.%s: secrets.%s must declare exactly one known provider among externalSecret, sealedSecret" $ctx.appKey $sn)) -}}
  {{- end -}}
{{- end }}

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
