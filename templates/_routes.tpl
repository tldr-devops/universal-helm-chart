{{/*
Gateway API route helpers (plan §30-§32).
The chart renders Routes only (never Gateways). apiVersion mapping:
  HTTPRoute/GRPCRoute      -> gateway.networking.k8s.io/v1
  TCPRoute/UDPRoute/TLSRoute -> gateway.networking.k8s.io/v1alpha2
Shorthand: route-level "port" (+ optional backend service ref) builds one
default rule; advanced mode keeps native rules with translated backends.
*/}}

{{/*
Resolve one backendRef shorthand into a native Gateway API backendRef.
Entry forms:
  native:            {group?,kind?,name,port,weight}
  chart shorthand:   {service:{ref|name}, port:<svcPortName|number>, weight?}
Service port NAMES are resolved to NUMBERS via the referenced Service config;
a missing port is inferred when the target exposes exactly one port.
Usage: include "uchart.routeBackendRef" (dict "root" $ "appKey" $k
       "entry" $entry "where" $where)
*/}}
{{- define "uchart.routeBackendRef" -}}
{{- $ctx := . -}}
{{- $e := default dict $ctx.entry -}}
{{- if hasKey $e "service" -}}
{{- $sref := get $e "service" -}}
{{- $lookup := include "uchart.serviceLookup" (dict "root" $ctx.root "appKey" $ctx.appKey "ref" (default "" (get $sref "ref"))) | fromJson -}}
{{- $knownPorts := dict -}}
{{- if $lookup.found -}}{{- $knownPorts = default dict $lookup.ports -}}{{- end -}}
{{- $portSpec := get $e "port" -}}
{{- $pnum := "" -}}
{{- if and (kindIs "float64" $portSpec) -}}{{- $pnum = $portSpec -}}
{{- else if not (empty $portSpec) -}}
{{- /* port given as a service port NAME -> resolve to number */ -}}
{{- $pd := get $knownPorts (toString $portSpec) -}}
{{- if empty $pd -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend port %q does not match any port of the referenced service" $ctx.where (toString $portSpec))) -}}
{{- end -}}
{{- $pnum = get ($pd | default dict) "port" -}}
{{- else -}}
{{- /* infer the single port */ -}}
{{- if eq (len $knownPorts) 1 -}}
{{- range $pn, $pv := $knownPorts -}}{{- $pnum = get ($pv | default dict) "port" -}}{{- end -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend requires an explicit port (zero or multiple candidate service ports)" $ctx.where)) -}}
{{- end -}}
{{- end -}}
{{- $out := dict "name" $lookup.name "port" $pnum -}}
{{- with (get $e "weight") -}}{{- $_ := set $out "weight" . -}}{{- end -}}
{{ toYaml $out }}
{{- else -}}
{{ toYaml $e }}
{{- end -}}
{{- end -}}

{{/*
Render the rules section of a route. Accepts either shorthand
(port [+ backend.service.ref]) or native rules[] with shorthand backendRefs.
Usage: include "uchart.routeRules" (dict "root" $ "appKey" $k "cfg" $routeCfg
       "where" $where)
*/}}
{{- define "uchart.routeRules" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- $rules := get $cfg "rules" -}}
{{- if $rules }}
rules:
{{- range $i, $r := $rules }}
{{- $rd := default dict $r -}}
{{- $body := dict -}}
{{- with (get $rd "matches") -}}{{- $_ := set $body "matches" . -}}{{- end -}}
{{- with (get $rd "filters") -}}{{- $_ := set $body "filters" . -}}{{- end -}}
{{- with (get $rd "timeouts") -}}{{- $_ := set $body "timeouts" . -}}{{- end -}}
{{- with (get $rd "sessionPersistence") -}}{{- $_ := set $body "sessionPersistence" . -}}{{- end -}}
{{- $refs := get $rd "backendRefs" -}}
{{- if $refs }}
{{- $translated := list -}}
{{- range $e := $refs -}}
{{- $translated = append $translated (fromYaml (include "uchart.routeBackendRef" (dict "root" $ctx.root "appKey" $ctx.appKey "entry" $e "where" (printf "%s.rules[%d]" $ctx.where $i)))) -}}
{{- end -}}
{{- $_ := set $body "backendRefs" $translated -}}
{{- end }}
{{ printf "- %s\n" (replace "\n" "\n  " (trim (toYaml $body))) }}
{{- end }}
{{- else if not (empty (get $cfg "port")) }}
rules:
{{ printf "- %s" (replace "\n" "\n  " (trim (toYaml (dict "backendRefs" (list (fromYaml (include "uchart.routeBackendRef" (dict "root" $ctx.root "appKey" $ctx.appKey
       "entry" (dict "service" (default (dict "ref" "default") (get (default dict (get $cfg "backend")) "service"))
                    "port" (get $cfg "port"))
       "where" $ctx.where)))))))) }}
{{- end }}
{{- end -}}

{{/*
Assemble a full Route document.
Usage: include "uchart.routeDoc" (dict "root" $ "appKey" $k "apiVersion" $av
       "kindName" $kindName "routeName" $rn "cfg" $routeCfg)
*/}}
{{- define "uchart.routeDocInner" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
apiVersion: {{ $ctx.apiVersion }}
kind: {{ $ctx.kindName }}
metadata:
  name: {{ include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey "name" $ctx.routeName) }}
  namespace: {{ include "uchart.namespace" $ctx.root }}
  labels:
    {{- include "uchart.labels" (dict "root" $ctx.root "name" $ctx.routeName "component" $ctx.appKey) | nindent 4 }}
spec:
  {{- with (get $cfg "parentRefs") }}
  parentRefs:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with (get $cfg "hostnames") }}
  hostnames:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- include "uchart.routeRules" (dict "root" $ctx.root "appKey" $ctx.appKey "cfg" $cfg "where" (printf "%s %s" $ctx.kindName $ctx.routeName)) | nindent 2 }}
{{- end }}

{{- define "uchart.routeDoc" -}}
{{- include "uchart.finalize" (dict "root" .root "kind" .kindName
      "logicalName" .routeName "appKey" .appKey
      "doc" (include "uchart.routeDocInner" .)) -}}
{{- end -}}
