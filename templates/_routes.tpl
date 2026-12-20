{{/*
Gateway API route helpers (plan §30-§32).
The chart renders Routes only (never Gateways). apiVersion mapping:
  HTTPRoute/GRPCRoute/TCPRoute/UDPRoute/TLSRoute -> gateway.networking.k8s.io/v1
Shorthand: route-level "port" (+ optional backend service ref) builds one
default rule; advanced mode keeps native rules with translated backends.

Chart contract for routes (fail-loud at render time, plan §59):
  - every route requires a non-empty "parentRefs" list naming pre-existing
    Gateways (literal names; the chart creates no Gateways)
  - exactly one of "rules" or the "port" shorthand per route
  - backendRefs entries are either chart shorthand {service:{ref|name},
    port, weight?} ("ref" = chart-managed Service, "name" = literal
    external/foreign Service) or native {group?,kind?,name,namespace?,
    port?,weight?}; weight 0 is preserved
*/}}

{{/*
Checked integer for ports/weights. Usage:
include "uchart.routeCheckedInt" (dict "where" $w "what" "'port'"
       "value" $v "min" 1 "max" 65535) -> validated integer (string form)
Accepts YAML numbers and digit strings; rejects bools/maps/lists,
non-integers, and out-of-range values.
*/}}
{{- define "uchart.routeCheckedInt" -}}
{{- $ctx := . -}}
{{- $v := $ctx.value -}}
{{- $iv := 0 -}}
{{- if kindIs "string" $v -}}
{{- if not (regexMatch "^[0-9]+$" $v) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: %s must be an integer between %d and %d, got %q" $ctx.where $ctx.what $ctx.min $ctx.max $v)) -}}
{{- end -}}
{{- $iv = int $v -}}
{{- else if kindIs "float64" $v -}}
{{- if ne $v (float64 (int $v)) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: %s must be an integer between %d and %d, got %v" $ctx.where $ctx.what $ctx.min $ctx.max $v)) -}}
{{- end -}}
{{- $iv = int $v -}}
{{- else if or (kindIs "int" $v) (kindIs "int64" $v) (kindIs "int32" $v) -}}
{{- $iv = int $v -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: %s must be an integer between %d and %d, got %v" $ctx.where $ctx.what $ctx.min $ctx.max $v)) -}}
{{- end -}}
{{- if or (lt $iv $ctx.min) (gt $iv $ctx.max) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: %s must be an integer between %d and %d, got %d" $ctx.where $ctx.what $ctx.min $ctx.max $iv)) -}}
{{- end -}}
{{- $iv -}}
{{- end -}}

{{/* Require a non-empty string field. Returns the value. */}}
{{- define "uchart.routeStringField" -}}
{{- $ctx := . -}}
{{- if or (not (kindIs "string" $ctx.value)) (eq $ctx.value "") -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: %s must be a non-empty string" $ctx.where $ctx.what)) -}}
{{- end -}}
{{- $ctx.value -}}
{{- end -}}

{{/*
Validate ONE route config (shape only; backend resolution happens in
uchart.routeBackendRef). Usage:
include "uchart.validateRoute" (dict "root" $ "appKey" $k
       "kindName" "HTTPRoute" "routeName" $rn "cfg" $rcfg)
*/}}
{{- define "uchart.validateRoute" -}}
{{- $ctx := . -}}
{{- $rk := toString (default "" (get $ctx "routeKey")) -}}
{{- if eq $rk "" -}}
{{- if eq $ctx.kindName "HTTPRoute" }}{{- $rk = "http" -}}
{{- else if eq $ctx.kindName "GRPCRoute" }}{{- $rk = "grpc" -}}
{{- else if eq $ctx.kindName "TCPRoute" }}{{- $rk = "tcp" -}}
{{- else if eq $ctx.kindName "UDPRoute" }}{{- $rk = "udp" -}}
{{- else if eq $ctx.kindName "TLSRoute" }}{{- $rk = "tls" -}}
{{- else }}{{- $rk = lower (toString $ctx.kindName) -}}
{{- end -}}
{{- end -}}
{{- $where := printf "apps.%s.routes.%s.%s (%s)" $ctx.appKey $rk $ctx.routeName $ctx.kindName -}}
{{- if not (kindIs "map" $ctx.cfg) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: route must be a map" $where)) -}}
{{- end -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- if empty $cfg -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: route is empty (requires 'parentRefs' and exactly one of 'rules' or 'port')" $where)) -}}
{{- end -}}
{{- $allowed := list "parentRefs" "hostnames" "port" "backend" "rules" -}}
{{- range $f := keys $cfg -}}
{{- if not (has $f $allowed) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: unknown route field %q (allowed: %s)" $where $f (join ", " $allowed))) -}}
{{- end -}}
{{- end -}}

{{- /* parentRefs: chart contract requires naming a pre-existing Gateway */ -}}
{{- if not (hasKey $cfg "parentRefs") -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'parentRefs' is required (chart contract: every Route must name at least one pre-existing Gateway; the chart creates no Gateways)" $where)) -}}
{{- end -}}
{{- $prs := get $cfg "parentRefs" -}}
{{- if not (kindIs "slice" $prs) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'parentRefs' must be a non-empty list" $where)) -}}
{{- end -}}
{{- if eq (len $prs) 0 -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'parentRefs' must be a non-empty list" $where)) -}}
{{- end -}}
{{- range $i, $pr := $prs -}}
{{- $pw := printf "%s.parentRefs[%d]" $where $i -}}
{{- if not (kindIs "map" $pr) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: parentRef must be a map" $pw)) -}}
{{- end -}}
{{- $prAllowed := list "group" "kind" "name" "namespace" "sectionName" "port" -}}
{{- range $f := keys $pr -}}
{{- if not (has $f $prAllowed) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: unknown parentRef field %q (allowed: %s)" $pw $f (join ", " $prAllowed))) -}}
{{- end -}}
{{- end -}}
{{- $_ := include "uchart.routeStringField" (dict "where" $pw "what" "'name'" "value" (get $pr "name")) -}}
{{- range $f := list "group" "kind" "namespace" "sectionName" -}}
{{- if hasKey $pr $f -}}
{{- $_ := include "uchart.routeStringField" (dict "where" $pw "what" (printf "'%s'" $f) "value" (get $pr $f)) -}}
{{- end -}}
{{- end -}}
{{- if hasKey $pr "port" -}}
{{- $_ := include "uchart.routeCheckedInt" (dict "where" $pw "what" "'port'" "value" (get $pr "port") "min" 1 "max" 65535) -}}
{{- end -}}
{{- end -}}

{{- /* hostnames: HTTP/GRPC/TLS only; TCP/UDPRoute have no such field */ -}}
{{- if hasKey $cfg "hostnames" -}}
{{- if or (eq $ctx.kindName "TCPRoute") (eq $ctx.kindName "UDPRoute") -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'hostnames' is not supported for %s routes" $where $ctx.kindName)) -}}
{{- end -}}
{{- $hs := get $cfg "hostnames" -}}
{{- if not (kindIs "slice" $hs) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'hostnames' must be a non-empty list" $where)) -}}
{{- end -}}
{{- if eq (len $hs) 0 -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'hostnames' must be a non-empty list" $where)) -}}
{{- end -}}
{{- range $i, $h := $hs -}}
{{- $_ := include "uchart.routeStringField" (dict "where" (printf "%s.hostnames[%d]" $where $i) "what" "hostname" "value" $h) -}}
{{- end -}}
{{- end -}}

{{- /* exactly one traffic definition: rules XOR port shorthand */ -}}
{{- $hasRules := hasKey $cfg "rules" -}}
{{- $hasPort := hasKey $cfg "port" -}}
{{- if and (hasKey $cfg "backend") (not $hasPort) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'backend' requires the 'port' shorthand (use 'rules' with 'backendRefs' for advanced backends)" $where)) -}}
{{- end -}}
{{- if and $hasRules $hasPort -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: ambiguous configuration - specify exactly one of 'rules' or 'port' (got both)" $where)) -}}
{{- end -}}
{{- if and (not $hasRules) (not $hasPort) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: requires exactly one of 'rules' or 'port' shorthand" $where)) -}}
{{- end -}}

{{- if $hasPort -}}
{{- $pv := get $cfg "port" -}}
{{- if or (kindIs "map" $pv) (kindIs "slice" $pv) (kindIs "bool" $pv) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'port' must be a number or a service port name" $where)) -}}
{{- end -}}
{{- if and (kindIs "string" $pv) (eq $pv "") -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'port' must be a non-empty number or service port name" $where)) -}}
{{- end -}}
{{- if not (kindIs "string" $pv) -}}
{{- $_ := include "uchart.routeCheckedInt" (dict "where" $where "what" "'port'" "value" $pv "min" 1 "max" 65535) -}}
{{- end -}}
{{- end -}}

{{- if hasKey $cfg "backend" -}}
{{- $be := get $cfg "backend" -}}
{{- if not (kindIs "map" $be) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'backend' must be a map with a 'service' entry" $where)) -}}
{{- end -}}
{{- range $f := keys $be -}}
{{- if ne $f "service" -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: unknown backend field %q (allowed: service)" $where $f)) -}}
{{- end -}}
{{- end -}}
{{- if not (hasKey $be "service") -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'backend' requires a 'service' entry ('ref' or 'name')" $where)) -}}
{{- end -}}
{{- end -}}

{{- if $hasRules -}}
{{- $rules := get $cfg "rules" -}}
{{- if not (kindIs "slice" $rules) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'rules' must be a non-empty list" $where)) -}}
{{- end -}}
{{- if eq (len $rules) 0 -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'rules' must be a non-empty list" $where)) -}}
{{- end -}}
{{- $ruleAllowed := list "backendRefs" -}}
{{- if eq $ctx.kindName "HTTPRoute" -}}
{{- $ruleAllowed = list "matches" "filters" "backendRefs" "timeouts" "sessionPersistence" -}}
{{- else if eq $ctx.kindName "GRPCRoute" -}}
{{- $ruleAllowed = list "matches" "filters" "backendRefs" -}}
{{- end -}}
{{- range $i, $r := $rules -}}
{{- $rw := printf "%s.rules[%d]" $where $i -}}
{{- if not (kindIs "map" $r) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: rule must be a map" $rw)) -}}
{{- end -}}
{{- range $f := keys $r -}}
{{- if not (has $f $ruleAllowed) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: unknown field %q for %s routes (allowed: %s)" $rw $f $ctx.kindName (join ", " $ruleAllowed))) -}}
{{- end -}}
{{- end -}}
{{- if not (hasKey $r "backendRefs") -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: requires a non-empty 'backendRefs' list" $rw)) -}}
{{- end -}}
{{- $refs := get $r "backendRefs" -}}
{{- if not (kindIs "slice" $refs) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'backendRefs' must be a non-empty list" $rw)) -}}
{{- end -}}
{{- if eq (len $refs) 0 -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: 'backendRefs' must be a non-empty list" $rw)) -}}
{{- end -}}
{{- range $f := list "matches" "filters" -}}
{{- if hasKey $r $f -}}
{{- $fv := get $r $f -}}
{{- if not (kindIs "slice" $fv) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: '%s' must be a non-empty list" $rw $f)) -}}
{{- end -}}
{{- if eq (len $fv) 0 -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: '%s' must be a non-empty list" $rw $f)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $f := list "timeouts" "sessionPersistence" -}}
{{- if hasKey $r $f -}}
{{- $fv := get $r $f -}}
{{- if or (not (kindIs "map" $fv)) (empty $fv) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: '%s' must be a non-empty map" $rw $f)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Validate an app's whole "routes" map: known route kinds only, each group a
non-empty map of named routes, each route validated by uchart.validateRoute.
Runs over the merged apps map (values + compose) from 00-validation.yaml so
compose-derived routes (compose.services.*.x-kubernetes.routes) are covered.
Usage: include "uchart.validateRouteGroups" (dict "root" $ "appKey" $k "cfg" $cfg)
*/}}
{{- define "uchart.validateRouteGroups" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- if hasKey $cfg "routes" -}}
{{- $routes := get $cfg "routes" -}}
{{- if not (kindIs "map" $routes) -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s.routes must be a map keyed by route kind (http, grpc, tcp, udp, tls)" $ctx.appKey)) -}}
{{- end -}}
{{- if empty $routes -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s.routes must be a non-empty map (remove 'routes' entirely to disable Gateway routes)" $ctx.appKey)) -}}
{{- end -}}
{{- $kindMap := dict "http" "HTTPRoute" "grpc" "GRPCRoute" "tcp" "TCPRoute" "udp" "UDPRoute" "tls" "TLSRoute" -}}
{{- range $rk, $group := $routes -}}
{{- if not (hasKey $kindMap $rk) -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s.routes: unknown route kind %q (allowed: http, grpc, tcp, udp, tls)" $ctx.appKey $rk)) -}}
{{- end -}}
{{- if not (kindIs "map" $group) -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s.routes.%s must be a non-empty map of named routes" $ctx.appKey $rk)) -}}
{{- end -}}
{{- if empty $group -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s.routes.%s must be a non-empty map of named routes" $ctx.appKey $rk)) -}}
{{- end -}}
{{- range $rn, $rcfg := $group -}}
{{- if eq (toString $rn) "" -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s.routes.%s: route name must not be empty" $ctx.appKey $rk)) -}}
{{- end -}}
{{- include "uchart.validateRoute" (dict "root" $ctx.root "appKey" $ctx.appKey "kindName" (get $kindMap $rk) "routeKey" $rk "routeName" $rn "cfg" $rcfg) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Resolve one backendRef shorthand into a native Gateway API backendRef.
Entry forms:
  native:            {group?,kind?,name,namespace?,port?,weight?}
  chart shorthand:   {service:{ref|name}, port:<svcPortName|number>, weight?}
Service port NAMES are resolved to NUMBERS via the referenced Service config;
a missing port is inferred when the target exposes exactly one port.
"ref" must resolve to a chart-managed Service (apps.<app>.services.*,
services.*, or "default" automatic service); "name" is a literal Service
name and therefore requires a numeric port. weight 0 is preserved.
Usage: include "uchart.routeBackendRef" (dict "root" $ "appKey" $k
        "entry" $entry "where" $where)
*/}}
{{- define "uchart.routeBackendRef" -}}
{{- $ctx := . -}}
{{- if not (kindIs "map" $ctx.entry) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backendRef must be a map" $ctx.where)) -}}
{{- end -}}
{{- $e := default dict $ctx.entry -}}
{{- $hasService := hasKey $e "service" -}}
{{- $hasNativeName := hasKey $e "name" -}}
{{- if and $hasService $hasNativeName -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backendRef must use either 'service' shorthand or native 'name', got both" $ctx.where)) -}}
{{- end -}}
{{- if $hasService -}}
{{- $allowed := list "service" "port" "weight" -}}
{{- range $f := keys $e -}}
{{- if not (has $f $allowed) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backendRef unknown field %q (allowed with 'service': service, port, weight)" $ctx.where $f)) -}}
{{- end -}}
{{- end -}}
{{- $weight := 0 -}}
{{- $hasWeight := hasKey $e "weight" -}}
{{- if $hasWeight -}}
{{- $weight = int (include "uchart.routeCheckedInt" (dict "where" $ctx.where "what" "'weight'" "value" (get $e "weight") "min" 0 "max" 65535)) -}}
{{- end -}}
{{- $sref := get $e "service" -}}
{{- if not (kindIs "map" $sref) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend 'service' must be a map with 'ref' or 'name'" $ctx.where)) -}}
{{- end -}}
{{- range $f := keys $sref -}}
{{- if and (ne $f "ref") (ne $f "name") -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend 'service' unknown field %q (allowed: ref, name)" $ctx.where $f)) -}}
{{- end -}}
{{- end -}}
{{- $hasRef := hasKey $sref "ref" -}}
{{- $hasName := hasKey $sref "name" -}}
{{- if and $hasRef $hasName -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend service must use either 'ref' or 'name', got both" $ctx.where)) -}}
{{- end -}}
{{- if and (not $hasRef) (not $hasName) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend service requires 'ref' (chart-managed) or 'name' (literal)" $ctx.where)) -}}
{{- end -}}
{{- $svcName := "" -}}
{{- $pnum := 0 -}}
{{- if $hasName -}}
{{- $svcName = include "uchart.routeStringField" (dict "where" $ctx.where "what" "backend service 'name'" "value" (get $sref "name")) -}}
{{- if not (hasKey $e "port") -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend for literal service %q requires an explicit numeric 'port' (cannot infer against a literal name)" $ctx.where $svcName)) -}}
{{- end -}}
{{- $pv := get $e "port" -}}
{{- if and (kindIs "string" $pv) (not (regexMatch "^[0-9]+$" $pv)) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend port %q cannot be resolved against literal service %q - use a numeric 'port' with 'name' backends" $ctx.where $pv $svcName)) -}}
{{- end -}}
{{- $pnum = int (include "uchart.routeCheckedInt" (dict "where" $ctx.where "what" "backend 'port'" "value" $pv "min" 1 "max" 65535)) -}}
{{- else -}}
{{- $ref := include "uchart.routeStringField" (dict "where" $ctx.where "what" "backend service 'ref'" "value" (get $sref "ref")) -}}
{{- $lookup := include "uchart.serviceLookup" (dict "root" $ctx.root "appKey" $ctx.appKey "ref" $ref) | fromJson -}}
{{- if not $lookup.found -}}
{{- if eq $ref "default" -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend service ref \"default\" does not match any chart-managed service (apps.%s has no automatic service: add a port with 'servicePort' or use 'name' for a literal service)" $ctx.where $ctx.appKey)) -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend service ref %q does not match any chart-managed service (apps.%s.services.* or services.*) - use 'name' for a literal external service" $ctx.where $ref $ctx.appKey)) -}}
{{- end -}}
{{- end -}}
{{- $svcName = toString $lookup.name -}}
{{- $knownPorts := default dict $lookup.ports -}}
{{- if not (hasKey $e "port") -}}
{{- if eq (len $knownPorts) 1 -}}
{{- range $pn, $pv := $knownPorts -}}
{{- $raw := $pv -}}
{{- if kindIs "map" $pv }}{{- $raw = get $pv "port" -}}{{- end -}}
{{- $pnum = int (include "uchart.routeCheckedInt" (dict "where" $ctx.where "what" "backend 'port'" "value" $raw "min" 1 "max" 65535)) -}}
{{- end -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend requires an explicit port (zero or multiple candidate service ports)" $ctx.where)) -}}
{{- end -}}
{{- else -}}
{{- $pv := get $e "port" -}}
{{- if kindIs "string" $pv -}}
{{- if regexMatch "^[0-9]+$" $pv -}}
{{- $pnum = int (include "uchart.routeCheckedInt" (dict "where" $ctx.where "what" "backend 'port'" "value" $pv "min" 1 "max" 65535)) -}}
{{- else -}}
{{- $pd := get $knownPorts $pv -}}
{{- if empty $pd -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend port %q does not match any port of the referenced service" $ctx.where $pv)) -}}
{{- end -}}
{{- $raw := $pd -}}
{{- if kindIs "map" $pd }}{{- $raw = get $pd "port" -}}{{- end -}}
{{- $pnum = int (include "uchart.routeCheckedInt" (dict "where" $ctx.where "what" "backend 'port'" "value" $raw "min" 1 "max" 65535)) -}}
{{- end -}}
{{- else if or (kindIs "float64" $pv) (kindIs "int" $pv) (kindIs "int64" $pv) (kindIs "int32" $pv) -}}
{{- $pnum = int (include "uchart.routeCheckedInt" (dict "where" $ctx.where "what" "backend 'port'" "value" $pv "min" 1 "max" 65535)) -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backend 'port' must be a number or a service port name" $ctx.where)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $out := dict "name" $svcName "port" $pnum -}}
{{- if $hasWeight }}{{- $_ := set $out "weight" $weight -}}{{- end -}}
{{ toYaml $out }}
{{- else -}}
{{- /* native backendRef: validate, then rebuild with only known fields */ -}}
{{- $allowed := list "group" "kind" "name" "namespace" "port" "weight" -}}
{{- range $f := keys $e -}}
{{- if not (has $f $allowed) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: backendRef unknown field %q (allowed: group, kind, name, namespace, port, weight)" $ctx.where $f)) -}}
{{- end -}}
{{- end -}}
{{- $nname := include "uchart.routeStringField" (dict "where" $ctx.where "what" "native backendRef 'name'" "value" (get $e "name")) -}}
{{- $out := dict "name" $nname -}}
{{- range $f := list "group" "kind" "namespace" -}}
{{- if hasKey $e $f -}}
{{- $_ := set $out $f (include "uchart.routeStringField" (dict "where" $ctx.where "what" (printf "'%s'" $f) "value" (get $e $f))) -}}
{{- end -}}
{{- end -}}
{{- if hasKey $e "port" -}}
{{- $pv := get $e "port" -}}
{{- if and (kindIs "string" $pv) (not (regexMatch "^[0-9]+$" $pv)) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: native backendRef 'port' must be a number, got %q" $ctx.where $pv)) -}}
{{- end -}}
{{- $_ := set $out "port" (int (include "uchart.routeCheckedInt" (dict "where" $ctx.where "what" "backend 'port'" "value" $pv "min" 1 "max" 65535))) -}}
{{- end -}}
{{- if hasKey $e "weight" -}}
{{- $_ := set $out "weight" (int (include "uchart.routeCheckedInt" (dict "where" $ctx.where "what" "'weight'" "value" (get $e "weight") "min" 0 "max" 65535))) -}}
{{- end -}}
{{- toYaml $out -}}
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
{{- if hasKey $cfg "rules" }}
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
{{- else if hasKey $cfg "port" }}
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
{{- include "uchart.validateRoute" (dict "root" $ctx.root "appKey" $ctx.appKey "kindName" $ctx.kindName "routeName" $ctx.routeName "cfg" $ctx.cfg) -}}
{{- $apiVersion := $ctx.apiVersion -}}
{{- if has $ctx.kindName (list "TCPRoute" "UDPRoute" "TLSRoute") -}}
{{- $apiVersion = "gateway.networking.k8s.io/v1" -}}
{{- end }}
apiVersion: {{ include "uchart.crdApiVersion" (dict "root" $ctx.root "group" "gateway.networking.k8s.io" "kind" $ctx.kindName "default" (trimPrefix "gateway.networking.k8s.io/" $apiVersion)) }}
kind: {{ $ctx.kindName }}
metadata:
  name: {{ include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey "name" $ctx.routeName) }}
  namespace: {{ include "uchart.namespace" $ctx.root }}
  labels:
    {{- include "uchart.labels" (dict "root" $ctx.root "name" $ctx.routeName "component" $ctx.appKey) | nindent 4 }}
spec:
  {{- with (get $cfg "parentRefs") }}
  {{- $prs := . -}}
  {{- $normalized := list -}}
  {{- range $pr := $prs }}
  {{- if hasKey $pr "port" }}{{ $_ := set $pr "port" (int (get $pr "port")) }}{{ end }}
  {{- $normalized = append $normalized $pr -}}
  {{- end }}
  parentRefs:
    {{- toYaml $normalized | nindent 4 }}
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
