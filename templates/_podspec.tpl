{{/*
PodSpec assembly: global <- app inheritance (plan §5, §12).
Usage: include "uchart.podSpec" (dict "root" $ "appKey" $k "cfg" $cfg "kind" $type)
Returns YAML of the pod spec (containers, scheduling, security, networking).
*/}}
{{- define "uchart.podSpec" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- $g := default dict $ctx.root.Values.global -}}

{{- /* --- containers --- */ -}}
{{- $containers := list }}
{{- $appContainerSC := get $cfg "containerSecurityContext" | default dict -}}
{{- if hasKey $cfg "containers" }}
{{- range $cn, $cc := (get $cfg "containers") }}
{{- $containers = append $containers (fromYaml (include "uchart.container" (dict "root" $ctx.root "appKey" $ctx.appKey "name" $cn "cfg" $cc "appContainerSecurityContext" $appContainerSC "isInit" false "mounts" (get $cc "mounts")))) }}
{{- end }}
{{- else }}
{{- /* implicit main container named after the app */}}
{{- $implicitCfg := mustDeepCopy $cfg -}}
{{- $_ := unset $implicitCfg "securityContext" -}}
{{- $containers = append $containers (fromYaml (include "uchart.container" (dict "root" $ctx.root "appKey" $ctx.appKey "name" $ctx.appKey "cfg" $implicitCfg "appContainerSecurityContext" $appContainerSC "isInit" false "mounts" (get $cfg "mounts")))) }}
{{- end }}
containers:
  {{- toYaml $containers | nindent 2 }}

{{- /* --- init containers (same container schema) --- */ -}}
{{- with (get $cfg "initContainers") }}
{{- $inits := list }}
{{- range $cn, $cc := . }}
{{- $inits = append $inits (fromYaml (include "uchart.container" (dict "root" $ctx.root "appKey" $ctx.appKey "name" $cn "cfg" $cc "appContainerSecurityContext" $appContainerSC "isInit" true "mounts" (get $cc "mounts")))) }}
{{- end }}
initContainers:
  {{- toYaml $inits | nindent 2 }}
{{- end }}

{{- /* --- unified volumes (canonical + mount-derived) --- */ -}}
{{- $vols := include "uchart.podVolumes" (dict "root" $ctx.root "appKey" $ctx.appKey "cfg" $cfg) -}}
{{- if $vols }}
volumes:
  {{- $vols | nindent 2 }}
{{- end }}

{{- /* --- service account: explicit name wins; app.serviceAccount generates one --- */ -}}
{{- $saName := get $cfg "serviceAccountName" -}}
{{- if and (not $saName) (hasKey $cfg "serviceAccount") (not (get (default dict (get $cfg "serviceAccount")) "name")) -}}
{{- $saName = include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey) -}}
{{- end -}}
{{- with $saName }}
serviceAccountName: {{ . }}
{{- end -}}
{{- if hasKey $cfg "automountServiceAccountToken" }}
automountServiceAccountToken: {{ get $cfg "automountServiceAccountToken" }}
{{- end -}}

{{- /* --- image pull secrets: app replaces global (list replace semantics) --- */ -}}
{{- $ips := default ($g.imagePullSecrets | default list) (get $cfg "imagePullSecrets") -}}
{{- if $ips }}
imagePullSecrets:
  {{- range $ips }}
    {{- if kindIs "string" . }}
  - name: {{ . | quote }}
    {{- else }}
      {{- toYaml (list .) | nindent 2 }}
    {{- end }}
  {{- end }}
{{- end -}}

{{- /* --- scheduling: maps deep-merge, lists replace --- */ -}}
{{- $ns := mergeOverwrite (mustDeepCopy ($g.nodeSelector | default dict)) (get $cfg "nodeSelector" | default dict) -}}
{{- if $ns }}
nodeSelector:
  {{- toYaml $ns | nindent 2 }}
{{- end -}}

{{- $tol := default ($g.tolerations | default list) (get $cfg "tolerations") -}}
{{- with $tol }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end -}}

{{- $aff := default ($g.affinity | default dict) (get $cfg "affinity") -}}
{{- with $aff }}
affinity:
  {{- toYaml . | nindent 2 }}
{{- end -}}

{{- $tsc := default ($g.topologySpreadConstraints | default list) (get $cfg "topologySpreadConstraints") -}}
{{- with $tsc }}
topologySpreadConstraints:
  {{- toYaml . | nindent 2 }}
{{- end -}}

{{- $pcn := default ($g.priorityClassName | default "") (get $cfg "priorityClassName") -}}
{{- with ($pcn | toString) }}
priorityClassName: {{ . | quote }}
{{- end -}}
{{- $rcn := default ($g.runtimeClassName | default "") (get $cfg "runtimeClassName") -}}
{{- with ($rcn | toString) }}
runtimeClassName: {{ . | quote }}
{{- end -}}
{{- with (get $cfg "schedulerName") }}
schedulerName: {{ . }}
{{- end -}}

{{- /* --- lifecycle timing --- */ -}}
{{- $tgps := default ($g.terminationGracePeriodSeconds) (get $cfg "terminationGracePeriodSeconds") -}}
{{- if not (empty $tgps) }}
terminationGracePeriodSeconds: {{ $tgps }}
{{- end -}}

{{- /* --- DNS & hosts --- */ -}}
{{- with (get $cfg "dnsPolicy") }}
dnsPolicy: {{ . }}
{{- end -}}
{{- with (get $cfg "dnsConfig") }}
dnsConfig:
  {{- toYaml . | nindent 2 }}
{{- end -}}
{{- with (get $cfg "hostAliases") }}
hostAliases:
  {{- toYaml . | nindent 2 }}
{{- end -}}
{{- if hasKey $cfg "hostNetwork" }}
hostNetwork: {{ get $cfg "hostNetwork" }}
{{- end -}}
{{- if hasKey $cfg "hostPID" }}
hostPID: {{ get $cfg "hostPID" }}
{{- end -}}
{{- if hasKey $cfg "hostIPC" }}
hostIPC: {{ get $cfg "hostIPC" }}
{{- end -}}
{{- if hasKey $cfg "enableServiceLinks" }}
enableServiceLinks: {{ get $cfg "enableServiceLinks" }}
{{- end -}}

{{- /* --- pod security context: global <- app --- */ -}}
{{- $psc := mergeOverwrite (mustDeepCopy ($g.securityContext | default dict)) (get $cfg "securityContext" | default dict) -}}
{{- if $psc }}
securityContext:
  {{- toYaml $psc | nindent 2 }}
{{- end -}}

{{- /* --- restart policy: Job defaults to Never; others render only when set --- */ -}}
{{- $rp := toString (default "" (get $cfg "restartPolicy")) -}}
{{- if eq $ctx.kind "Job" }}
restartPolicy: {{ default "Never" $rp }}
{{- else if ne $rp "" }}
restartPolicy: {{ $rp }}
{{- end -}}
{{- end -}}
