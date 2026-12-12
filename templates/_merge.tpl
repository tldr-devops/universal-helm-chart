{{/*
Advanced mutation (plan §48): release-level patches applied to generated
documents after all other assembly steps.

  patches:
    - target:
        kind: Deployment      # required
        app: api              # owner app key (omit = any)
        name: main            # logical resource name (omit = any)
      type: merge             # merge (JSON Merge Patch) | json6902
      patch: {...}            # merge: object deep-merged; json6902: op list

JSON6902 supported ops: add / remove / replace / copy / move / test over MAP
targets (RFC-6901 pointers). Operations addressing ARRAY elements are not
supported by this engine - replace the whole list via a merge patch instead;
such ops fail with a clear message rather than being ignored.
*/}}

{{/*
Collect patches matching a document target.
Usage: include "uchart.matchingPatches" (dict "root" $ "kind" $kind
       "logicalName" $name "appKey" $ownerAppOrEmpty) -> YAML list of patches
*/}}
{{- define "uchart.matchingPatches" -}}
{{- $ctx := . -}}
{{- $out := list -}}
{{- range $p := ($ctx.root.Values.patches | default list) }}
  {{- $pd := default dict $p -}}
  {{- $t := default dict (get $pd "target") -}}
  {{- if ne (toString (default $ctx.kind (get $t "kind"))) $ctx.kind }}{{ continue }}{{- end }}
  {{- if hasKey $t "app" -}}
    {{- if ne (toString (get $t "app")) ($ctx.appKey | toString) }}{{ continue }}{{- end }}
  {{- end }}
  {{- if hasKey $t "name" -}}
    {{- if ne (toString (get $t "name")) ($ctx.logicalName | toString) }}{{ continue }}{{- end }}
  {{- end }}
  {{- $out = append $out $pd -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/*
Resolve a JSON Pointer against a doc tree. Returns YAML of the value.
Usage: include "uchart.ptrGet" (dict "doc" $doc "pointer" "/spec/replicas")
*/}}
{{- define "uchart.ptrGet" -}}
{{- $segs := splitList "/" (trimPrefix "/" .pointer) -}}
{{- $cur := .doc -}}
{{- $found := true -}}
{{- range $s := $segs }}
  {{- if eq $s "" }}{{ continue }}{{ end }}
  {{- $t := replace "~1" "/" $s -}}
  {{- $t = replace "~0" "~" $t -}}
  {{- if or (not (kindIs "map" $cur)) (not (hasKey $cur $t)) }}
    {{- $found = false }}
    {{- break }}
  {{- end }}
  {{- $cur = get $cur $t -}}
{{- end -}}
{{- if $found }}{{ toYaml $cur }}{{ end -}}
{{- end -}}

{{/*
Apply ONE json6902 operation to a doc dict (map targets only).
Usage: include "uchart.applyOp" (dict "doc" $doc "op" $op)
*/}}
{{- define "uchart.applyOp" -}}
{{- $ctx := . -}}
{{- if not (kindIs "map" $ctx.op) -}}
{{- include "uchart.fail" (dict "msg" "json6902 operation must be a map with 'op' and 'path'") -}}
{{- end -}}
{{- $op := default dict $ctx.op -}}
{{- $kind := toString (default "" (get $op "op")) -}}
{{- $path := toString (default "" (get $op "path")) -}}
{{- if eq $path "" -}}
{{- include "uchart.fail" (dict "msg" (printf "json6902 %q: 'path' is required" $kind)) -}}
{{- end -}}
{{- $rawSegs := splitList "/" (trimPrefix "/" $path) -}}
{{- /* unescape RFC-6901 tokens (~1 -> /, ~0 -> ~) */ -}}
{{- $segs := list -}}
{{- range $s := $rawSegs -}}
  {{- $t := replace "~1" "/" $s -}}
  {{- $t = replace "~0" "~" $t -}}
  {{- if ne $t "" }}{{- $segs = append $segs $t -}}{{- end -}}
{{- end -}}
{{- if eq (len $segs) 0 -}}
{{- include "uchart.fail" (dict "msg" (printf "json6902 %q: path must address a map key (array/root ops unsupported)" $path)) -}}
{{- end -}}
{{- $leaf := last $segs -}}
{{- $parentSegs := slice $segs 0 (sub (len $segs) 1) -}}
{{- $parent := $ctx.doc -}}
{{- range $s := $parentSegs }}
  {{- if not (kindIs "map" $parent) }}{{- include "uchart.fail" (dict "msg" (printf "json6902 %q: intermediate segment %q does not address a map (array element ops unsupported)" $path $s)) -}}{{- end -}}
  {{- if not (hasKey $parent $s) }}{{- include "uchart.fail" (dict "msg" (printf "json6902 %q: intermediate segment %q is missing (parent path must exist)" $path $s)) -}}{{- end -}}
  {{- $parent = get $parent $s -}}
  {{- if not (kindIs "map" $parent) }}{{- include "uchart.fail" (dict "msg" (printf "json6902 %q: intermediate segment %q does not address a map (array element ops unsupported)" $path $s)) -}}{{- end -}}
{{- end -}}
{{- if not (kindIs "map" $parent) -}}
{{- include "uchart.fail" (dict "msg" (printf "json6902 %q: target parent is not a map (array element ops unsupported; use type: merge to replace lists)" $path)) -}}
{{- end -}}

{{- if eq $kind "add" -}}
{{- $_ := set $parent $leaf (get $op "value") -}}
{{- else if eq $kind "replace" -}}
{{- if not (hasKey $parent $leaf) -}}
{{- include "uchart.fail" (dict "msg" (printf "json6902 replace: key %q missing at %s" $leaf $path)) -}}
{{- end -}}
{{- $_ := set $parent $leaf (get $op "value") -}}
{{- else if eq $kind "remove" -}}
{{- if not (hasKey $parent $leaf) -}}
{{- include "uchart.fail" (dict "msg" (printf "json6902 remove: key %q missing at %s" $leaf $path)) -}}
{{- end -}}
{{- $_ := unset $parent $leaf -}}
{{- else if or (eq $kind "copy") (eq $kind "move") -}}
{{- $from := toString (default "" (get $op "from")) -}}
{{- if eq $from "" -}}
{{- include "uchart.fail" (dict "msg" (printf "json6902 %s: 'from' is required" $kind)) -}}
{{- end -}}
{{- $valYaml := include "uchart.ptrGet" (dict "doc" $ctx.doc "pointer" $from) -}}
{{- if eq (trim $valYaml) "" -}}
{{- include "uchart.fail" (dict "msg" (printf "json6902 %s: source %q does not exist" $kind $from)) -}}
{{- end -}}
{{- $_ := set $parent $leaf (fromYaml $valYaml) -}}
{{- if eq $kind "move" -}}{{- include "uchart.applyOp" (dict "doc" $ctx.doc "op" (dict "op" "remove" "path" (get $op "from"))) -}}{{- end -}}
{{- else if eq $kind "test" -}}
{{- $cur := trimSuffix "\n" (include "uchart.ptrGet" (dict "doc" $ctx.doc "pointer" $path)) -}}
{{- $want := trimSuffix "\n" (toYaml (get $op "value")) -}}
{{- if ne $cur $want -}}
{{- include "uchart.fail" (dict "msg" (printf "json6902 test failed at %s: have %s want %s" $path $cur $want)) -}}
{{- end -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "unsupported json6902 op %q" $kind)) -}}
{{- end -}}
{{- end -}}

{{/*
Finalize ANY generated document: applies matching release-level patches.
Usage: include "uchart.finalize" (dict "root" $ "kind" $kind
       "logicalName" $name "appKey" $ownerAppOrEmpty "doc" $yamlString)
Returns final YAML string. Unknown patch types fail loudly.
*/}}
{{- define "uchart.finalize" -}}
{{- $ctx := . -}}
{{- $patches := include "uchart.matchingPatches" (dict "root" $ctx.root "kind" $ctx.kind "logicalName" $ctx.logicalName "appKey" $ctx.appKey) | fromYamlArray -}}
{{- if empty $patches }}{{ $ctx.doc }}{{ else }}
{{- $doc := mustDeepCopy (fromYaml $ctx.doc) -}}
{{- range $p := $patches }}
  {{- $ptype := default "merge" (get $p "type") -}}
  {{- if eq $ptype "merge" -}}
    {{- $patch := get $p "patch" -}}
    {{- if empty $patch -}}
      {{- include "uchart.fail" (dict "msg" (printf "patches[%s]: merge patch body is empty" $ctx.logicalName)) -}}
    {{- end -}}
    {{- if not (kindIs "map" $patch) -}}
      {{- include "uchart.fail" (dict "msg" (printf "patches[%s]: merge patch body must be a map" $ctx.logicalName)) -}}
    {{- end -}}
    {{- $doc = mergeOverwrite $doc ($patch | deepCopy) -}}
  {{- else if eq $ptype "json6902" -}}
    {{- $ops := get $p "patch" -}}
    {{- if not (kindIs "slice" $ops) -}}
      {{- include "uchart.fail" (dict "msg" (printf "patches[%s]: json6902 patch body must be a non-empty list of operations" $ctx.logicalName)) -}}
    {{- end -}}
    {{- if eq (len $ops) 0 -}}
      {{- include "uchart.fail" (dict "msg" (printf "patches[%s]: json6902 patch body is empty" $ctx.logicalName)) -}}
    {{- end -}}
    {{- range $op := $ops -}}
      {{- include "uchart.applyOp" (dict "doc" $doc "op" $op) -}}
    {{- end -}}
  {{- else -}}
    {{- include "uchart.fail" (dict "msg" (printf "patches: unsupported type %q (allowed: merge, json6902)" $ptype)) -}}
  {{- end -}}
{{- end -}}
{{- toYaml $doc -}}
{{- end -}}
{{- end -}}
