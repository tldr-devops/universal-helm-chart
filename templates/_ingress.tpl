{{/*
Ingress helpers (plan §29): backend service reference resolution with
port-name inference against the referenced chart-managed Service config.
*/}}

{{/*
Look up a chart-managed Service config by logical ref.
Returns dict {name, ports(map), found(bool)}; "default" resolves to the
app's automatic service. Usage:
include "uchart.serviceLookup" (dict "root" $ "appKey" $ownerOrEmpty "ref" $r)
*/}}
{{- define "uchart.serviceLookup" -}}
{{- $ctx := . -}}
{{- $appKey := $ctx.appKey | toString -}}
{{- $ref := toString .ref -}}
{{- if and (ne $appKey "") (eq $ref "default") -}}
{{- /* automatic service of an app */ -}}
{{- $c := fromYaml (include "uchart.getAppCfg" (dict "root" $ctx.root "appKey" $appKey)) -}}
{{- $autoPorts := dict -}}
{{- range $pn, $pd := (get $c "ports" | default dict) -}}
{{- if and (kindIs "map" $pd) (hasKey $pd "servicePort") -}}
{{- $_ := set $autoPorts $pn (dict "port" (get $pd "servicePort")) -}}
{{- end -}}
{{- end -}}
{{- printf "%s" (dict "name" (include "uchart.resourceName" (dict "root" $ctx.root "app" $appKey)) "ports" $autoPorts "found" (not (empty $autoPorts)) | toJson) -}}
{{- else -}}
{{- $svcCfg := dict -}}
{{- if ne $appKey "" -}}
{{- $appCfg := fromYaml (include "uchart.getAppCfg" (dict "root" $ctx.root "appKey" $appKey)) -}}
{{- $svcCfg = get (get $appCfg "services" | default dict) $ref -}}
{{- end -}}
{{- if or (empty $svcCfg) (not $svcCfg) -}}
{{- $svcCfg = get ($ctx.root.Values.services | default dict) $ref -}}
{{- end -}}
{{- if not $svcCfg -}}
{{- printf "%s" (dict "found" false | toJson) -}}
{{- else -}}
{{- printf "%s" (dict "name" (include "uchart.serviceName" (dict "root" $ctx.root "appKey" $appKey "spec" (dict "ref" $ref))) "ports" (get $svcCfg "ports") "found" true | toJson) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Resolve one Ingress backend into native form.
Usage: include "uchart.ingressBackend" (dict "root" $ "appKey" $owner
       "backend" $backend)
*/}}
{{- define "uchart.ingressBackend" -}}
{{- $ctx := . -}}
{{- $b := default dict $ctx.backend -}}
{{- with (get $b "resource") }}
resource:
  {{- toYaml . | nindent 2 }}
{{- end -}}
{{- if hasKey $b "service" -}}
{{- $sref := get $b "service" -}}
{{- /* plan §29: backend.port sits as a sibling of backend.service */ -}}
{{- $portSpec := coalesce (get $b "port") (get $sref "port") -}}
{{- $lookup := include "uchart.serviceLookup" (dict "root" $ctx.root "appKey" $ctx.appKey "ref" (default "" (get $sref "ref"))) | fromJson -}}
{{- $sname := "" -}}
{{- if hasKey $sref "name" -}}
{{- $sname = get $sref "name" -}}
{{- else -}}
{{- if not $lookup.found -}}
{{- include "uchart.fail" (dict "msg" (printf "ingress backend service ref %q does not match any chart-managed service" (default "?" (get $sref "ref")))) -}}
{{- end -}}
{{- $sname = $lookup.name -}}
{{- end -}}
{{- /* resolve port: explicit number/name, or infer when the target service
       exposes exactly one port */ -}}
{{- $knownPorts := dict -}}
{{- if $lookup.found -}}{{- $knownPorts = default dict $lookup.ports -}}{{- end -}}
{{- $pnum := "" -}}{{- $pname := "" -}}
{{- if kindIs "map" $portSpec -}}
{{- $pnum = get $portSpec "number" -}}
{{- $pname = toString (default "" (get $portSpec "name")) -}}
{{- else if kindIs "float64" $portSpec -}}
{{- $pnum = $portSpec -}}
{{- else if kindIs "string" $portSpec -}}
{{- $pname = $portSpec -}}
{{- end -}}
{{- if and (eq (toString $pnum) "") (eq $pname "") -}}
{{- if eq (len $knownPorts) 1 -}}
{{- range $pn, $pv := $knownPorts -}}{{- $pname = $pn -}}{{- end -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" "ingress backend requires an explicit port (cannot infer: zero or multiple service ports)") -}}
{{- end -}}
{{- end -}}
service:
  name: {{ $sname }}
  port:
    {{- if ne (toString $pnum) "" }}
    number: {{ $pnum }}
    {{- else }}
    name: {{ $pname }}
    {{- end }}
{{- end -}}
{{- end -}}
