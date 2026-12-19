{{/*
Normalization helpers: image resolution, env/envFrom, ports, container building.
All list/map output is deterministic (maps are ranged in sorted key order).
*/}}

{{/*
Resolve container image string.
Usage: include "uchart.image" (dict "root" $ "image" <string|map>)
Compact:  "registry/repo:tag"          structured: {repository, tag, digest, pullPolicy}
global.imageRegistry prefixes images without a registry host; digest wins over tag.
*/}}
{{- define "uchart.image" -}}
{{- $ctx := . -}}
{{- $g := default dict $ctx.root.Values.global -}}
{{- $img := $ctx.image -}}
{{- if empty $img -}}
{{- include "uchart.fail" (dict "msg" "missing image (required for every container)") -}}
{{- end -}}
{{- $repository := "" -}}{{- $tag := "" -}}{{- $digest := "" -}}
{{- if kindIs "string" $img -}}
  {{- $repository = $img -}}
  {{- /* split off digest */ -}}
  {{- if contains "@" $repository -}}
    {{- $parts := splitList "@" $repository -}}
    {{- $digest = index $parts 1 -}}
    {{- $repository = index $parts 0 -}}
  {{- end -}}
  {{- /* split off tag only when the last ':' segment has no '/' (else registry port) */ -}}
  {{- $colonParts := splitList ":" $repository -}}
  {{- $tail := last $colonParts -}}
  {{- if and (gt (len $colonParts) 1) (not (contains "/" $tail)) -}}
    {{- $tag = $tail -}}
    {{- $repository = join ":" (initial $colonParts) -}}
  {{- end -}}
{{- else if kindIs "map" $img -}}
  {{- $repository = default "" (get $img "repository") -}}
  {{- $tag = toString (default "" (get $img "tag")) -}}
  {{- $digest = toString (default "" (get $img "digest")) -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "invalid image %v: must be a string or {repository, tag, digest}" $img)) -}}
{{- end -}}
{{- if empty $repository -}}
{{- include "uchart.fail" (dict "msg" "image.repository is empty") -}}
{{- end -}}
{{- /* apply global registry when the repository has no explicit host */ -}}
{{- $reg := default "" $g.imageRegistry -}}
{{- if not (empty $reg) -}}
  {{- $firstSeg := index (splitList "/" $repository) 0 -}}
  {{- if not (or (contains "." $firstSeg) (contains ":" $firstSeg) (eq $firstSeg "localhost")) -}}
    {{- $repository = printf "%s/%s" (trimSuffix "/" $reg) $repository -}}
  {{- end -}}
{{- end -}}
{{- if not (empty $digest) -}}
{{- $digest = trimPrefix "@" $digest -}}
{{- printf "%s@%s" $repository $digest -}}
{{- else if not (empty $tag) -}}
{{- printf "%s:%s" $repository $tag -}}
{{- else -}}
{{- $repository -}}
{{- end -}}
{{- end -}}

{{/*
Normalize one env entry value into a native env var fragment map.
Usage: include "uchart.envEntry" (dict "root" $ "appKey" $k "key" $name "value" $val)
Scalar -> {name,value}; {value:..} passthrough; {secret|config:{ref|name,key}} ->
secretKeyRef/configMapKeyRef via logical reference resolution; native
{name?,value,valueFrom} objects pass through untouched.
Returns YAML of the final env item (with "name" set).
*/}}
{{- define "uchart.envEntry" -}}
{{- $ctx := . -}}
{{- $v := $ctx.value -}}
{{- if kindIs "map" $v -}}
  {{- if hasKey $v "secret" -}}
    {{- $s := get $v "secret" -}}
    {{- $ref := dict "root" $ctx.root "appKey" $ctx.appKey "spec" $s -}}
    {{- dict "name" $ctx.key "valueFrom" (dict "secretKeyRef" (dict "name" (include "uchart.secretName" $ref) "key" (required (printf "universal-app: apps.%s.env.%s.secret.key is required" $ctx.appKey $ctx.key) (get $s "key")))) | toYaml -}}
  {{- else if hasKey $v "config" -}}
    {{- $c := get $v "config" -}}
    {{- $ref := dict "root" $ctx.root "appKey" $ctx.appKey "spec" $c -}}
    {{- dict "name" $ctx.key "valueFrom" (dict "configMapKeyRef" (dict "name" (include "uchart.configMapName" $ref) "key" (required (printf "universal-app: apps.%s.env.%s.config.key is required" $ctx.appKey $ctx.key) (get $c "key")))) | toYaml -}}
  {{- else if hasKey $v "fieldRef" -}}
    {{- dict "name" $ctx.key "valueFrom" (dict "fieldRef" (get $v "fieldRef")) | toYaml -}}
  {{- else if or (hasKey $v "valueFrom") (hasKey $v "value") -}}
    {{- mergeOverwrite (mustDeepCopy $v) (dict "name" $ctx.key) | toYaml -}}
  {{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s.env.%s: invalid entry (allowed: scalar, {value}, {secret:{...}}, {config:{...}}, {fieldRef}, native valueFrom)" $ctx.appKey $ctx.key)) -}}
  {{- end -}}
{{- else -}}
{{- dict "name" $ctx.key "value" (toString $v) | toYaml -}}
{{- end -}}
{{- end -}}

{{/*
Render the full env list for one container: global.env <- app/container env merged per key.
Usage: include "uchart.envList" (dict "root" $ "appKey" $k "env" <map>)
*/}}
{{- define "uchart.envList" -}}
{{- $ctx := . -}}
{{- $g := default dict $ctx.root.Values.global -}}
{{- $merged := mergeOverwrite (mustDeepCopy ($g.env | default dict)) ($ctx.env | default dict) -}}
{{- range $k, $v := $merged }}
{{ printf "- %s" (replace "\n" "\n  " (include "uchart.envEntry" (dict "root" $ctx.root "appKey" $ctx.appKey "key" $k "value" $v))) | trimSuffix "\n" }}
{{- end -}}
{{- end -}}

{{/*
Render envFrom list. Entries: {config:{ref|name}} / {secret:{ref|name}} /
native {configMapRef|secretRef|prefix}. Usage:
include "uchart.envFromList" (dict "root" $ "appKey" $k "envFrom" <list>)
*/}}
{{- define "uchart.envFromList" -}}
{{- $ctx := . -}}
{{- range $i, $e := $ctx.envFrom }}
  {{- if kindIs "map" $e -}}
    {{- if hasKey $e "config" -}}
      {{- $ref := dict "root" $ctx.root "appKey" $ctx.appKey "spec" (get $e "config") -}}
- configMapRef:
    name: {{ include "uchart.configMapName" $ref }}
    {{- with (get $e "optional") }}optional: {{ . }}{{ end }}
    {{- else if hasKey $e "secret" -}}
      {{- $ref := dict "root" $ctx.root "appKey" $ctx.appKey "spec" (get $e "secret") -}}
- secretRef:
    name: {{ include "uchart.secretName" $ref }}
    {{- with (get $e "optional") }}optional: {{ . }}{{ end }}
    {{- else if or (hasKey $e "configMapRef") (hasKey $e "secretRef") (hasKey $e "prefix") -}}
{{ printf "- %s" (replace "\n" "\n  " (toYaml $e)) | trimSuffix "\n" }}
    {{- else -}}
      {{- include "uchart.fail" (dict "msg" (printf "apps.%s.envFrom[%d]: invalid entry (allowed: {config|secret:{ref|name}}, native configMapRef/secretRef)" $ctx.appKey $i)) -}}
    {{- end -}}
  {{- else -}}
    {{- include "uchart.fail" (dict "msg" (printf "apps.%s.envFrom[%d]: must be a mapping" $ctx.appKey $i)) -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{/*
Validate and normalize one port definition. Returns nothing on success,
fails on invalid input. Usage: include "uchart.validatePort" (dict ... )
portDef: int | {containerPort, protocol, appProtocol}
*/}}
{{- define "uchart.portNameValid" -}}
{{- $n := .name | toString -}}
{{- if or (gt (len $n) 15) (ne $n (regexReplaceAll "[^a-z0-9-]" $n "")) (hasPrefix "-" $n) (hasSuffix "-" $n) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: invalid port name %q (IANA_SVC_NAME: lowercase alnum/hyphen, max 15 chars)" .where $n)) -}}
{{- end -}}
{{- end -}}

{{/*
Build one container dict. Usage:
$yaml := include "uchart.container" (dict "root" $ "appKey" $k "name" $cn
         "cfg" $cfg "isInit" false)
Supported keys: image, command, args, ports, env, envFrom, resources,
securityContext, probes{liveness,readiness,startup}, lifecycle, workingDir.
Mounts/volumeMounts are injected by the caller (phase 2).
*/}}
{{- define "uchart.container" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- $g := default dict $ctx.root.Values.global -}}
{{- $out := dict "name" $ctx.name -}}
{{- $_ := set $out "image" (include "uchart.image" (dict "root" $ctx.root "image" ($cfg.image | default (get $cfg "image")))) -}}
{{- with (get $cfg "imagePullPolicy") -}}{{- $_ := set $out "imagePullPolicy" . -}}{{- end -}}
{{- with (get $cfg "command") -}}{{- $_ := set $out "command" . -}}{{- end -}}
{{- with (get $cfg "args") -}}{{- $_ := set $out "args" . -}}{{- end -}}
{{- with (get $cfg "workingDir") -}}{{- $_ := set $out "workingDir" . -}}{{- end -}}

{{- /* ports */ -}}
{{- $ports := get $cfg "ports" -}}
{{- if $ports -}}
{{- $list := list -}}
{{- range $pn, $pd := $ports -}}
  {{- include "uchart.portNameValid" (dict "name" $pn "where" (printf "apps.%s(%s).ports" $ctx.appKey $ctx.name)) -}}
  {{- $cp := $pd -}}{{- $protocol := "TCP" -}}{{- $appProtocol := "" -}}
  {{- if kindIs "map" $pd -}}
    {{- $cp = get $pd "containerPort" -}}
    {{- $protocol = default "TCP" (get $pd "protocol") -}}
    {{- $appProtocol = toString (default "" (get $pd "appProtocol")) -}}
  {{- end -}}
  {{- if not (kindIs "float64" $cp) -}}
    {{- include "uchart.fail" (dict "msg" (printf "apps.%s(%s).ports.%s: containerPort must be an integer, got %v (%T)" $ctx.appKey $ctx.name $pn $cp $cp)) -}}
  {{- end -}}
  {{- if or (lt $cp 1.0) (gt $cp 65535.0) -}}
    {{- include "uchart.fail" (dict "msg" (printf "apps.%s(%s).ports.%s: containerPort %v out of range [1,65535]" $ctx.appKey $ctx.name $pn $cp)) -}}
  {{- end -}}
  {{- $entry := dict "name" $pn "containerPort" (int $cp) "protocol" $protocol -}}
  {{- if ne $appProtocol "" -}}{{- $_ := set $entry "appProtocol" $appProtocol -}}{{- end -}}
  {{- $list = append $list $entry -}}
{{- end -}}
{{- if $list -}}{{- $_ := set $out "ports" $list -}}{{- end -}}
{{- end -}}

{{- /* env + envFrom */ -}}
{{- $envYaml := include "uchart.envList" (dict "root" $ctx.root "appKey" $ctx.appKey "env" (get $cfg "env")) -}}
{{- if $envYaml -}}{{- $_ := set $out "env" (fromYamlArray $envYaml) -}}{{- end -}}
{{- $ef := get $cfg "envFrom" -}}
{{- if $ef -}}
{{- $efYaml := include "uchart.envFromList" (dict "root" $ctx.root "appKey" $ctx.appKey "envFrom" $ef) -}}
{{- if $efYaml -}}{{- $_ := set $out "envFrom" (fromYamlArray $efYaml) -}}{{- end -}}
{{- end -}}

{{- /* resources & securityContext: global <- app container defaults <- container */ -}}
{{- $res := mergeOverwrite (mustDeepCopy ($g.resources | default dict)) (get $cfg "resources" | default dict) -}}
{{- if $res -}}{{- $_ := set $out "resources" $res -}}{{- end -}}
{{- $sc := mergeOverwrite (mustDeepCopy ($g.containerSecurityContext | default dict)) (get $ctx "appContainerSecurityContext" | default dict) (get $cfg "securityContext" | default dict) -}}
{{- if $sc -}}{{- $_ := set $out "securityContext" $sc -}}{{- end -}}

{{- /* probes */ -}}
{{- $probes := get $cfg "probes" -}}
{{- if $probes -}}
  {{- range $pt, $pv := $probes -}}
    {{- if not (has $pt (list "liveness" "readiness" "startup")) -}}
      {{- include "uchart.fail" (dict "msg" (printf "apps.%s(%s): unknown probe %q (allowed: liveness, readiness, startup)" $ctx.appKey $ctx.name $pt)) -}}
    {{- end -}}
    {{- if not (kindIs "map" $pv) -}}
      {{- include "uchart.fail" (dict "msg" (printf "apps.%s(%s).probes.%s: must be a probe object" $ctx.appKey $ctx.name $pt)) -}}
    {{- end -}}
    {{- $key := ternary "livenessProbe" (ternary "readinessProbe" "startupProbe" (eq $pt "readiness")) (eq $pt "liveness") -}}
    {{- $_ := set $out $key $pv -}}
  {{- end -}}
{{- end -}}

{{- /* lifecycle */ -}}
{{- with (get $cfg "lifecycle") -}}{{- $_ := set $out "lifecycle" . -}}{{- end -}}

{{- /* unified mounts -> volumeMounts */ -}}
{{- $mounts := get $ctx "mounts" -}}
{{- if $mounts -}}
{{- $vm := include "uchart.volumeMounts" (dict "root" $ctx.root "appKey" $ctx.appKey "mounts" $mounts) -}}
{{- if $vm -}}{{- $_ := set $out "volumeMounts" (fromYamlArray $vm) -}}{{- end -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}
