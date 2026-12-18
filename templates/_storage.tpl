{{/*
Storage helpers: unified mounts -> Volume + VolumeMount normalization,
canonical volumes map, PVC shorthand (plan §18-§21).
*/}}

{{/*
Validate a logical resource name usable as volume name / mount key.
Usage: include "uchart.validateLogicalName" (dict "name" $n "where" $where)
*/}}
{{- define "uchart.validateLogicalName" -}}
{{- $n := .name | toString -}}
{{- if or (eq $n "") (gt (len $n) 63)
      (ne $n (regexReplaceAll "[^a-z0-9-]" (lower $n) ""))
      (hasPrefix "-" $n) (hasSuffix "-" $n) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: invalid logical name %q ([a-z0-9-], no leading/trailing hyphens, max 63 chars)" .where $n)) -}}
{{- end -}}
{{- end -}}

{{/*
Resolve a PVC reference spec ({name|ref}) possibly carrying shorthand
creation fields ({size, storageClass, accessMode[s]}). Returns claimName.
Usage: include "uchart.pvcClaimName" (dict "root" $ "appKey" $k "spec" $spec
       "fallbackName" <logical name for implicit pvc>)
When the spec defines creation shorthand (size etc.) without ref/name, an
implicit PVC named after fallbackName is registered in the global implicit
list via .Implicits (caller-provided dict used as accumulator).
*/}}
{{- define "uchart.pvcClaimName" -}}
{{- $ctx := . -}}
{{- $spec := default dict $ctx.spec -}}
{{- $hasSize := or (hasKey $spec "size") (hasKey $spec "storageClass") (hasKey $spec "accessMode") (hasKey $spec "accessModes") -}}
{{- if or (hasKey $spec "ref") (hasKey $spec "name") -}}
{{- include "uchart.pvcName" (dict "root" $ctx.root "appKey" $ctx.appKey "spec" $spec) -}}
{{- else if $hasSize -}}
{{- /* implicit PVC created from mount shorthand */ -}}
{{- $implicits := get $ctx "implicits" -}}
{{- if $implicits -}}
{{- $_ := set $implicits (get $ctx "fallbackName") $spec -}}
{{- end -}}
{{- include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey "name" (get $ctx "fallbackName")) -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: pvc reference requires 'ref', 'name' or creation shorthand like 'size' (%v)" $ctx.appKey $spec)) -}}
{{- end -}}
{{- end -}}

{{/*
Render one volume SOURCE fragment (the part below "- name:").
Recognized wrappers resolve logical refs; everything else passes through.
Usage: include "uchart.volumeSource" (dict "root" $ "appKey" $k "src" $source)
*/}}
{{- define "uchart.volumeSource" -}}
{{- $ctx := . -}}
{{- $src := default dict $ctx.src -}}
{{- if hasKey $src "persistentVolumeClaim" -}}
{{- $pspec := get $src "persistentVolumeClaim" -}}
{{- $ref := dict "root" $ctx.root "appKey" $ctx.appKey "spec" $pspec "fallbackName" ($ctx.fallbackName | default "data") -}}
persistentVolumeClaim:
  claimName: {{ include "uchart.pvcClaimName" $ref }}
{{- else if hasKey $src "configMap" -}}
{{- $cspec := get $src "configMap" -}}
{{- $ref := dict "root" $ctx.root "appKey" $ctx.appKey "spec" $cspec -}}
configMap:
  name: {{ include "uchart.configMapName" $ref }}
  {{- with (get $cspec "defaultMode") }}defaultMode: {{ . }}{{ end }}
  {{- with (get $cspec "items") }}
  items:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with (get $cspec "optional") }}optional: {{ . }}{{ end }}
{{- else if hasKey $src "secret" -}}
{{- $sspec := get $src "secret" -}}
{{- $ref := dict "root" $ctx.root "appKey" $ctx.appKey "spec" $sspec -}}
secret:
  secretName: {{ include "uchart.secretName" $ref }}
  {{- with (get $sspec "defaultMode") }}defaultMode: {{ . }}{{ end }}
  {{- with (get $sspec "items") }}
  items:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with (get $sspec "optional") }}optional: {{ . }}{{ end }}
{{- else if kindIs "map" $src -}}
{{- if empty $src -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: volume source is empty (need e.g. emptyDir, hostPath, configMap...)" $ctx.appKey)) -}}
{{- else -}}
{{- toYaml $src -}}
{{- end -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: invalid volume source %v" $ctx.appKey $src)) -}}
{{- end -}}
{{- end -}}

{{/*
Normalize one mount entry into a volume source fragment.
Usage: include "uchart.mountVolumeSource" (dict "root" $ "appKey" $k
       "name" $mountName "m" $mountCfg "implicits" $implicitsDict)
*/}}
{{- define "uchart.mountVolumeSource" -}}
{{- $ctx := . -}}
{{- $m := default dict $ctx.m -}}
{{- $sources := list "pvc" "config" "secret" "emptyDir" "volume" "raw" -}}
{{- $found := list -}}
{{- range $s := $sources -}}{{- if hasKey $m $s -}}{{- $found = append $found $s -}}{{- end -}}{{- end -}}
{{- if ne (len $found) 1 -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: mounts.%s must define exactly one source among pvc/config/secret/emptyDir/volume/raw (got: %s)" $ctx.appKey $ctx.name (join ", " $found))) -}}
{{- end -}}
{{- $s := index $found 0 -}}
{{- if eq $s "pvc" -}}
{{- $pspec := get $m "pvc" -}}
persistentVolumeClaim:
  claimName: {{ include "uchart.pvcClaimName" (dict "root" $ctx.root "appKey" $ctx.appKey "spec" $pspec "fallbackName" $ctx.name "implicits" (get $ctx "implicits")) }}
{{- else if eq $s "config" -}}
{{- $cspec := default dict (get $m "config") -}}
{{- $key := get $cspec "key" -}}
configMap:
  name: {{ include "uchart.configMapName" (dict "root" $ctx.root "appKey" $ctx.appKey "spec" $cspec) }}
  {{- if $key }}
  items:
    - key: {{ $key }}
      path: {{ $key }}
  {{- end }}
  {{- with (get $cspec "defaultMode") }}defaultMode: {{ . }}{{ end }}
  {{- with (get $cspec "optional") }}optional: {{ . }}{{ end }}
{{- else if eq $s "secret" -}}
{{- $sspec := default dict (get $m "secret") -}}
{{- $key := get $sspec "key" -}}
secret:
  secretName: {{ include "uchart.secretName" (dict "root" $ctx.root "appKey" $ctx.appKey "spec" $sspec) }}
  {{- if $key }}
  items:
    - key: {{ $key }}
      path: {{ $key }}
  {{- end }}
  {{- with (get $sspec "defaultMode") }}defaultMode: {{ . }}{{ end }}
  {{- with (get $sspec "optional") }}optional: {{ . }}{{ end }}
{{- else if eq $s "emptyDir" -}}
{{- $ed := get $m "emptyDir" -}}
emptyDir:
  {{- if kindIs "map" $ed }}{{ toYaml $ed | nindent 2 }}{{ else }}{}{{ end }}
{{- else if eq $s "volume" -}}
{{- /* reference an entry from the app's canonical volumes map */ -}}
{{- $vspec := default dict (get $m "volume") -}}
{{- $vref := toString (default $vspec (get $vspec "ref")) -}}
{{- $appCfg := fromYaml (include "uchart.getAppCfg" (dict "root" $ctx.root "appKey" $ctx.appKey)) -}}
{{- $volumes := get $appCfg "volumes" | default dict -}}
{{- if not (hasKey $volumes $vref) -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: mounts.%s.volume.ref %q does not match any apps.%s.volumes.* entry" $ctx.appKey $ctx.name $vref $ctx.appKey)) -}}
{{- end -}}
{{ include "uchart.volumeSource" (dict "root" $ctx.root "appKey" $ctx.appKey "src" (get $volumes $vref) "fallbackName" $vref) }}
{{- else -}}
{{ include "uchart.volumeSource" (dict "root" $ctx.root "appKey" $ctx.appKey "src" (get $m "raw")) }}
{{- end -}}
{{- end -}}

{{/*
Assemble the pod volumes list for an app:
canonical volumes + volumes derived from mounts (implicit container and/or
explicit containers). Usage:
include "uchart.podVolumes" (dict "root" $ "appKey" $k "cfg" $cfg)
*/}}
{{- define "uchart.podVolumes" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- $implicits := dict -}}
{{- $entries := dict -}}
{{- /* canonical volumes first (sorted) */ -}}
{{- range $vn, $vsrc := (get $cfg "volumes" | default dict) -}}
{{- include "uchart.validateLogicalName" (dict "name" $vn "where" (printf "apps.%s.volumes" $ctx.appKey)) -}}
{{- $_ := set $entries $vn (include "uchart.volumeSource" (dict "root" $ctx.root "appKey" $ctx.appKey "src" $vsrc "fallbackName" $vn)) -}}
{{- end -}}
{{- /* derive from mounts */ -}}
{{- $mountSets := list -}}
{{- if not (hasKey $cfg "containers") -}}
{{- $mountSets = append $mountSets (get $cfg "mounts") -}}
{{- else -}}
{{- range $cn, $cc := (get $cfg "containers") -}}
{{- $mountSets = append $mountSets (get $cc "mounts") -}}
{{- end -}}
{{- end -}}
{{- range $ms := $mountSets -}}
{{- range $mn, $m := ($ms | default dict) -}}
{{- include "uchart.validateLogicalName" (dict "name" $mn "where" (printf "apps.%s mounts" $ctx.appKey)) -}}
{{- if and (not (get (default dict $m) "volumeClaimTemplate")) (not (hasKey $entries $mn)) -}}
{{- $_ := set $entries $mn (include "uchart.mountVolumeSource" (dict "root" $ctx.root "appKey" $ctx.appKey "name" $mn "m" $m "implicits" $implicits)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- /* emit volumes + remember implicit PVCs for later rendering via side channel:
       implicits are re-collected by the pvc template independently */ -}}
{{- range $vn, $src := $entries }}
- name: {{ $vn }}
  {{- $src | nindent 2 }}
{{- end -}}
{{- end -}}

{{/*
Render ONE volumeMount entry (without the list dash).
Usage: include "uchart.volumeMountEntry" (dict "root" $ "appKey" $k
       "name" $mn "m" $mountCfg)
*/}}
{{- define "uchart.volumeMountEntry" -}}
{{- $ctx := . -}}
{{- $m := default dict $ctx.m -}}
{{- $path := get $m "path" -}}
{{- if not (and (kindIs "string" $path) (hasPrefix "/" $path)) -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: mounts.%s.path must be an absolute path, got %v" $ctx.appKey $ctx.name $path)) -}}
{{- end -}}
{{- /* file mounts (single key) default to read-only */ -}}
{{- $fileMount := or (and (hasKey $m "config") (hasKey (default dict (get $m "config")) "key")) (and (hasKey $m "secret") (hasKey (default dict (get $m "secret")) "key")) -}}
{{- $ro := false -}}
{{- if hasKey $m "readOnly" -}}
{{- $ro = get $m "readOnly" -}}
{{- else if $fileMount -}}
{{- $ro = true -}}
{{- end -}}
name: {{ $ctx.name }}
mountPath: {{ $path }}
readOnly: {{ $ro }}
{{- with (get $m "subPath") }}
subPath: {{ . }}
{{- end }}
{{- with (get $m "subPathExpr") }}
subPathExpr: {{ . }}
{{- end }}
{{- if and $fileMount (not (hasKey $m "subPath")) }}
subPath: {{ default (get (default dict (get $m "secret")) "key") (get (default dict (get $m "config")) "key") }}
{{- end }}
{{- end -}}

{{/*
Render volumeMounts for one mounts map.
Usage: include "uchart.volumeMounts" (dict "root" $ "appKey" $k "mounts" $mounts)
*/}}
{{- define "uchart.volumeMounts" -}}
{{- $ctx := . -}}
{{- range $mn, $m := ($ctx.mounts | default dict) -}}
{{- include "uchart.validateLogicalName" (dict "name" $mn "where" (printf "apps.%s mounts" $ctx.appKey)) -}}
{{- if get (default dict $m) "volumeClaimTemplate" -}}
{{ printf "- %s\n" (replace "\n" "\n  " (include "uchart.volumeMountEntry" (dict "root" $ctx.root "appKey" $ctx.appKey "name" $mn "m" $m))) }}
{{- else -}}
{{- $srcKeys := list "pvc" "config" "secret" "emptyDir" "volume" "raw" -}}
{{- $count := 0 -}}
{{- range $sk := $srcKeys -}}{{- if hasKey ($m | default dict) $sk -}}{{- $count = add $count 1 -}}{{- end -}}{{- end -}}
{{- if ne $count 1 -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: mounts.%s must define exactly one source among pvc/config/secret/emptyDir/volume/raw" $ctx.appKey $mn)) -}}
{{- end -}}
{{ printf "- %s\n" (replace "\n" "\n  " (include "uchart.volumeMountEntry" (dict "root" $ctx.root "appKey" $ctx.appKey "name" $mn "m" $m))) }}
{{- end -}}
{{- end -}}
{{- end -}}
