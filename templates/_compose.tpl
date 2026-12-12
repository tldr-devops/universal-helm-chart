{{/*
Docker Compose frontend (plan §50-§53): normalizes compose.services into the
same internal application model used by apps.*, then everything renders through
the shared pipeline. Unsupported semantics fail loudly (§53).
*/}}

{{/*
Merged application map: .Values.apps <- compose-derived apps.
Compose keys shadowing existing apps keys fail (they would silently win).
Usage: $apps := fromYaml (include "uchart.allApps" .)
*/}}
{{- define "uchart.allApps" -}}
{{- $root := . -}}
{{- $out := deepCopy ($root.Values.apps | default dict) -}}
{{- range $name, $svc := (get ($root.Values.compose | default dict) "services" | default dict) }}
{{- if hasKey $out $name -}}
{{- include "uchart.fail" (dict "msg" (printf "compose.services.%s shadows an existing apps.%s definition - rename one of them" $name $name)) -}}
{{- end -}}
{{- $_ := set $out $name (fromYaml (include "uchart.composeApp" (dict "root" $root "name" $name "svc" $svc))) -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/*
Merged root ConfigMap map: .Values.configMaps <- compose configs with content.
Usage: $cms := fromYaml (include "uchart.allConfigMaps" .)
*/}}
{{- define "uchart.allConfigMaps" -}}
{{- $root := . -}}
{{- $out := deepCopy ($root.Values.configMaps | default dict) -}}
{{- range $name, $ccfg := (get ($root.Values.compose | default dict) "configs" | default dict) }}
{{- $c := default dict $ccfg -}}
{{- if hasKey $c "content" -}}
{{- if hasKey $out $name -}}
{{- include "uchart.fail" (dict "msg" (printf "compose.configs.%s shadows an existing configMaps.%s" $name $name)) -}}
{{- end -}}
{{- $_ := set $out $name (dict "data" (dict (default (printf "%s.conf" $name) (get $c "target")) (get $c "content"))) -}}
{{- else if hasKey $c "file" -}}
{{- include "uchart.fail" (dict "msg" (printf "compose.configs.%s uses 'file' which Helm cannot read from the client filesystem - inline it via 'content' or reference an existing ConfigMap" $name)) -}}
{{- end -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/*
Compose healthcheck duration -> whole Kubernetes probe seconds.
Usage: int (include "uchart.composeDurationSeconds" (dict "service" $n
        "field" "interval" "value" $v "min" 1))
Accepted: a bare integer (seconds) or a composite duration of integer
h/m/s components (e.g. "30s", "1m30s"). Fractional / sub-second units
and unknown units are rejected rather than rounded, because probe
fields are integer seconds and silently changing the timing would be
wrong. Values below "min" are likewise rejected.
*/}}
{{- define "uchart.composeDurationSeconds" -}}
{{- $ctx := . -}}
{{- $str := toString $ctx.value -}}
{{- /* Integral float64 values (how Helm may surface YAML numbers) stringify
       in exponent form (2147483647 -> "2.147483647e+09"); render them as
       plain integers first. Non-integral floats keep their decimal form
       and are rejected by the grammar below. */ -}}
{{- if and (kindIs "float64" $ctx.value) (eq $ctx.value (float64 (int $ctx.value))) -}}
  {{- $str = printf "%d" (int $ctx.value) -}}
{{- end -}}
{{- $secs := 0 -}}
{{- $valid := false -}}
{{- $maxSecs := 2147483647 -}}
{{- if regexMatch "^[0-9]+$" $str -}}
  {{- $secs = atoi $str -}}
  {{- $valid = true -}}
{{- else if regexMatch "^([0-9]+[hms])+$" $str -}}
  {{- $valid = true -}}
  {{- range $part := regexFindAll "[0-9]+[hms]" $str -1 -}}
    {{- $num := atoi (regexReplaceAll "[hms]$" $part "") -}}
    {{- $unit := regexReplaceAll "^[0-9]+" $part "" -}}
    {{- $mult := 1 -}}
    {{- if eq $unit "h" }}{{- $mult = 3600 -}}
    {{- else if eq $unit "m" }}{{- $mult = 60 -}}
    {{- end -}}
    {{- /* Bound component and running sum BEFORE multiplying/adding:
           otherwise a huge component (e.g. 1147797409030816545h) wraps
           int64 arithmetic to a small positive value (16) that would
           pass the final range check below. */ -}}
    {{- if gt $num (int (div (sub $maxSecs $secs) $mult)) -}}
      {{- $valid = false -}}
    {{- else -}}
      {{- $secs = int (add $secs (mul $num $mult)) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- if or (not $valid) (lt $secs (int $ctx.min)) (gt $secs $maxSecs) -}}
  {{- include "uchart.fail" (dict "msg" (printf "compose.services.%s.healthcheck.%s: invalid duration %q (expected integer seconds or a duration using h/m/s units, e.g. \"30s\" or \"1m30s\", of at least %d second(s))" $ctx.service $ctx.field $str $ctx.min)) -}}
{{- end -}}
{{- $secs -}}
{{- end -}}

{{/*
Translate ONE compose service into an internal app configuration.
Usage: include "uchart.composeApp" (dict "root" $ "name" $n "svc" $svcCfg)
*/}}
{{- define "uchart.composeApp" -}}
{{- $ctx := . -}}
{{- $svc := default dict $ctx.svc -}}

{{- /* --- unsupported compose semantics fail explicitly (plan §53) --- */ -}}
{{- range $f := list "depends_on" "links" "network_mode" "ipc" "pid" "devices"
                     "build" "extends" "profiles" "networks" }}
  {{- if hasKey $svc $f }}
    {{- include "uchart.fail" (dict "msg" (printf "compose.services.%s: unsupported compose field %q - express it through native Kubernetes concepts or x-kubernetes" $ctx.name $f)) }}
  {{- end }}
{{- end }}

{{- $app := dict -}}

{{- /* --- image / command / args --- */ -}}
{{- with (get $svc "image") }}{{- $_ := set $app "image" . }}{{- end }}
{{- with (get $svc "entrypoint") }}{{- $_ := set $app "command" . }}{{- end }}
{{- /* compose "command" carries arguments (entrypoint is the executable) */ -}}
{{- with (get $svc "command") }}
  {{- if kindIs "string" . }}{{- $_ := set $app "args" (list .) }}
  {{- else }}{{- $_ := set $app "args" . }}{{- end }}
{{- end }}
{{- with (get $svc "working_dir") }}{{- $_ := set $app "workingDir" . }}{{- end }}
{{- with (get $svc "user") }}
  {{- $up := regexSplit ":" (toString .) -1 -}}
  {{- $usc := dict "runAsUser" (int (index $up 0)) -}}
  {{- if gt (len $up) 1 -}}{{- $_ := set $usc "runAsGroup" (int (index $up 1)) -}}{{- end -}}
  {{- $_ := set $app "securityContext" $usc -}}
{{- end }}

{{- /* --- environment: map or list["K=V"] -> scalar env --- */ -}}
{{- $env := dict -}}
{{- $rawEnv := get $svc "environment" -}}
{{- if kindIs "map" $rawEnv -}}
{{- range $ek, $ev := $rawEnv -}}{{- if not (empty $ev) -}}{{- $_ := set $env $ek (toString $ev) -}}{{- end -}}{{- end -}}
{{- else if kindIs "slice" $rawEnv -}}
{{- range $line := $rawEnv -}}
  {{- $kv := regexSplit "=" $line 2 -}}
  {{- if eq (len $kv) 2 -}}{{- $_ := set $env (index $kv 0) (index $kv 1) -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- if not (empty $env) }}{{- $_ := set $app "env" $env }}{{- end }}

{{- /* --- ports: "host:cont[/proto]" publishes, bare "cont" only exposes --- */ -}}
{{- $ports := dict -}}
{{- $autoSvc := false -}}
{{- range $pline := (get $svc "ports" | default list) }}
  {{- $spec := toString $pline -}}
  {{- $proto := "tcp" -}}
  {{- if regexMatch "(?i).*/udp$" $spec }}{{- $proto = "udp" -}}{{- end }}
  {{- $spec = regexReplaceAll "(?i)/(tcp|udp)$" $spec "" }}
  {{- $parts := splitList ":" $spec -}}
  {{- $container := "" -}}{{- $published := "" -}}
  {{- if eq (len $parts) 1 }}{{- $container = index $parts 0 -}}
  {{- else if eq (len $parts) 2 }}{{- $published = index $parts 0 -}}{{- $container = index $parts 1 -}}
  {{- else if eq (len $parts) 3 }}{{- $published = index $parts 1 -}}{{- $container = index $parts 2 -}}
  {{- else }}
    {{- include "uchart.fail" (dict "msg" (printf "compose.services.%s: invalid ports entry %q" $ctx.name $pline)) }}
  {{- end }}
  {{- $pname := ternary (printf "u%s" $container) (printf "t%s" $container) (eq $proto "udp") -}}
  {{- if hasKey $ports $pname }}
    {{- include "uchart.fail" (dict "msg" (printf "compose.services.%s: duplicate effective port name %q (adjust published/container ports)" $ctx.name $pname)) }}
  {{- end }}
  {{- $pd := dict "containerPort" ($container | int) "protocol" (upper $proto) -}}
  {{- if ne $published "" }}{{- $_ := set $pd "servicePort" ($published | int) -}}{{- $autoSvc = true -}}{{- end }}
  {{- $_ := set $ports $pname $pd -}}
{{- end -}}
{{- range $eline := (get $svc "expose" | default list) }}
  {{- $espec := toString $eline -}}
  {{- $eproto := "tcp" -}}
  {{- if regexMatch "(?i).*/udp$" $espec }}{{- $eproto = "udp" -}}{{- end }}
  {{- $espec = regexReplaceAll "(?i)/(tcp|udp)$" $espec "" }}
  {{- $ename := ternary (printf "u%s" $espec) (printf "t%s" $espec) (eq $eproto "udp") -}}
  {{- if not (hasKey $ports $ename) }}
    {{- $_ := set $ports $ename (dict "containerPort" ($espec | int) "protocol" (upper $eproto) "servicePort" ($espec | int)) -}}
    {{- $autoSvc = true -}}
  {{- end }}
{{- end -}}
{{- if not (empty $ports) }}{{- $_ := set $app "ports" $ports }}{{- end }}

{{- /* --- volumes: named -> implicit PVC mounts; anonymous -> emptyDir;
        binds are rejected --- */ -}}
{{- $mounts := dict -}}
{{- range $vline := (get $svc "volumes" | default list) }}
  {{- $vspec := toString $vline -}}
  {{- $ro := false -}}
  {{- if regexMatch ":(ro|rw)$" $vspec }}{{- $ro = eq (substr (sub (len $vspec) 3) 3 $vspec) ":ro" -}}{{- $vspec = substr 0 (sub (len $vspec) 3) $vspec -}}{{- end }}
  {{- $vp := splitList ":" $vspec -}}
  {{- $src := "" -}}{{- $mpath := "" -}}
  {{- if eq (len $vp) 2 }}{{- $src = index $vp 0 -}}{{- $mpath = index $vp 1 -}}
  {{- else if eq (len $vp) 1 }}{{- $mpath = index $vp 0 -}}
  {{- else }}
    {{- include "uchart.fail" (dict "msg" (printf "compose.services.%s: invalid volumes entry %q" $ctx.name $vline)) }}
  {{- end }}
  {{- if and (ne $src "") (contains "/" $src) }}
    {{- include "uchart.fail" (dict "msg" (printf "compose.services.%s: bind mount %q is not supported (use named volumes, emptyDir, or the apps API)" $ctx.name $vline)) }}
  {{- end }}
  {{- $m := dict "path" $mpath -}}
  {{- if $ro }}{{- $_ := set $m "readOnly" true -}}{{- end }}
  {{- if eq $src "" }}
    {{- $_ := set $m "emptyDir" (dict) -}}
  {{- else }}
    {{- $_ := set $m "pvc" (dict "size" "10Gi") -}}
  {{- end }}
  {{- $mkey := ternary $src (printf "anon-%s" (sha256sum $mpath | trunc 8)) (ne $src "") -}}
  {{- $_ := set $mounts $mkey $m -}}
{{- end -}}

{{- /* --- configs: references become file mounts backed by chart ConfigMaps --- */ -}}
{{- range $cline := (get $svc "configs" | default list) }}
  {{- $cspec := toString $cline -}}
  {{- $cname := $cspec -}}{{- $ctarget := "" -}}
  {{- if kindIs "map" $cline -}}
    {{- $cname = get ($cline | default dict) "source" -}}
    {{- $ctarget = get ($cline | default dict) "target" -}}
  {{- end }}
  {{- $cm := dict "config" (dict "ref" $cname) -}}
  {{- if ne $ctarget "" }}{{- $_ := set $cm "path" $ctarget -}}{{- $_ := set $cm "readOnly" true -}}
  {{- else }}{{- $_ := set $cm "path" (printf "/etc/compose/%s" $cname) -}}{{- $_ := set $cm "readOnly" true -}}{{- end }}
  {{- $_ := set $mounts (printf "cfg-%s" $cname) $cm -}}
{{- end -}}

{{- /* --- secrets: external-only; plaintext content is forbidden (plan §26) --- */ -}}
{{- range $sline := (get $svc "secrets" | default list) }}
  {{- $sspec := toString $sline -}}
  {{- $sname := $sspec -}}{{- $starget := "" -}}
  {{- if kindIs "map" $sline -}}
    {{- $sname = get ($sline | default dict) "source" -}}
    {{- $starget = get ($sline | default dict) "target" -}}
  {{- end }}
  {{- $scfg := get (get ($ctx.root.Values.compose | default dict) "secrets" | default dict) $sname | default dict -}}
  {{- if hasKey ($scfg | default dict) "content" }}
    {{- include "uchart.fail" (dict "msg" (printf "compose.secrets.%s uses inline 'content' - plaintext secrets are not allowed; use external secrets, sealedSecrets or ExternalSecrets" $sname)) }}
  {{- end }}
  {{- /* compose secrets are pre-existing cluster Secrets (literal name) */ -}}
  {{- $sm := dict "secret" (dict "name" $sname) "readOnly" true -}}
  {{- $_ := set $sm "path" (default (printf "/run/secrets/%s" $sname) $starget) -}}
  {{- $_ := set $mounts (printf "sec-%s" $sname) $sm -}}
{{- end -}}
{{- if not (empty $mounts) }}{{- $_ := set $app "mounts" $mounts }}{{- end }}

{{- /* --- healthcheck -> livenessProbe --- */ -}}
{{- $hc := get $svc "healthcheck" | default dict -}}
{{- if and (hasKey $hc "test") (not (get $hc "disable")) }}
  {{- $probe := dict -}}
  {{- $test := get $hc "test" -}}
  {{- if kindIs "string" $test }}{{- $_ := set $probe "exec" (dict "command" (list "sh" "-c" $test)) -}}
  {{- else if and (gt (len $test) 0) (eq (index $test 0) "CMD-SHELL") }}{{- $_ := set $probe "exec" (dict "command" (list "sh" "-c" (index $test 1))) -}}
  {{- else }}{{- $_ := set $probe "exec" (dict "command" (slice $test 1)) -}}{{- end }}
  {{- if hasKey $hc "interval" }}{{- $_ := set $probe "periodSeconds" (int (include "uchart.composeDurationSeconds" (dict "service" $ctx.name "field" "interval" "value" (get $hc "interval") "min" 1))) }}{{- end }}
  {{- if hasKey $hc "timeout" }}{{- $_ := set $probe "timeoutSeconds" (int (include "uchart.composeDurationSeconds" (dict "service" $ctx.name "field" "timeout" "value" (get $hc "timeout") "min" 1))) }}{{- end }}
  {{- with (get $hc "retries") }}{{- $_ := set $probe "failureThreshold" . }}{{- end }}
  {{- if hasKey $hc "start_period" }}{{- $_ := set $probe "initialDelaySeconds" (int (include "uchart.composeDurationSeconds" (dict "service" $ctx.name "field" "start_period" "value" (get $hc "start_period") "min" 0))) }}{{- end }}
  {{- $_ := set $app "probes" (dict "liveness" $probe) -}}
{{- end -}}

{{- /* --- deploy: replicas / resources --- */ -}}
{{- $deploy := get $svc "deploy" | default dict -}}
{{- with (get $deploy "replicas") }}{{- $_ := set $app "replicas" . }}{{- end }}
{{- $res := get $deploy "resources" | default dict -}}
{{- if or (hasKey $res "limits") (hasKey $res "reservations") }}
  {{- $_ := set $app "resources" (dict
        "limits" (default dict (get $res "limits"))
        "requests" (default dict (get $res "reservations"))) -}}
{{- end }}

{{- /* --- restart policy: honored for Job/CronJob/Pod types, ignored for
        controllers (documented ceiling) --- */ -}}
{{- with (get $svc "restart") }}{{- $_ := set $app "composeRestart" (toString .) }}{{- end }}

{{- /* --- x-kubernetes extensions win over translated fields (deep merge) --- */ -}}
{{- $xk := get $svc "x-kubernetes" -}}
{{- if $xk }}{{- $app = mergeOverwrite $app ($xk | deepCopy) }}{{- end }}

{{- /* --- resolve compose restart onto the final workload type --- */ -}}
{{- $finalType := default "Deployment" (get $app "type") -}}
{{- $cr := get $app "composeRestart" -}}
{{- if $cr }}
  {{- if or (eq $finalType "Pod") (eq $finalType "Job") (eq $finalType "CronJob") }}
    {{- if eq $cr "no" }}{{- $_ := set $app "restartPolicy" "Never" -}}
    {{- else if eq $cr "on-failure" }}{{- $_ := set $app "restartPolicy" "OnFailure" -}}
    {{- else if eq $finalType "Pod" }}{{- $_ := set $app "restartPolicy" "Always" -}}
    {{- else }}
      {{- include "uchart.fail" (dict "msg" (printf "compose.services.%s: restart %q is invalid for %s workloads" $ctx.name $cr $finalType)) }}
    {{- end }}
  {{- end }}
  {{- /* controllers (Deployment/StatefulSet/DaemonSet): pods are always
         restarted - compose restart values carry no extra meaning here */ -}}
  {{- $_ := unset $app "composeRestart" -}}
{{- end }}

{{- /* --- implicit image requirement still applies --- */ -}}
{{- if empty (get $app "image") }}
{{- include "uchart.fail" (dict "msg" (printf "compose.services.%s: missing image" $ctx.name)) }}
{{- end }}

{{- toYaml $app -}}
{{- end -}}

{{/*
Look up an app configuration from the MERGED apps map (values + compose).
Usage: $app := fromYaml (include "uchart.getAppCfg" (dict "root" $ "appKey" $k))
*/}}
{{- define "uchart.getAppCfg" -}}
{{- $ctx := . -}}
{{- $apps := fromYaml (include "uchart.allApps" $ctx.root) -}}
{{- toYaml (get $apps ($ctx.appKey | toString)) -}}
{{- end -}}
