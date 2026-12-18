{{/*
Core resource helpers: Services, PVCs, config checksums, cluster-scope gate.
*/}}

{{/* Fail unless cluster-scoped resources are allowed (plan §61). */}}
{{- define "uchart.requireClusterScope" -}}
{{- $g := default dict .root.Values.global -}}
{{- if not ($g.allowClusterScopedResources) -}}
{{- include "uchart.fail" (dict "msg" (printf "%s requires global.allowClusterScopedResources: true (attempted to create a cluster-scoped object)" .what)) -}}
{{- end -}}
{{- end -}}

{{/*
Deterministic checksum over an app's chart-managed ConfigMaps (plan §62).
Covers app-local configs (data + binaryData). Returns "" when none exist.
Usage: include "uchart.configChecksum" (dict "root" $ "appKey" $k "cfg" $cfg)
*/}}
{{- define "uchart.configChecksum" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- $configs := get $cfg "configs" | default dict -}}
{{- if not (empty $configs) -}}
{{- $buf := "" -}}
{{- range $cn, $ccfg := $configs -}}
{{- $buf = printf "%s%s\x00%s%s" $buf $cn (toYaml (get ($ccfg | default dict) "data") | default "") (toYaml (get ($ccfg | default dict) "binaryData") | default "") -}}
{{- end -}}
{{- sha256sum $buf -}}
{{- end -}}
{{- end -}}

{{/*
Resolve a Service reference ({name|ref}) to a concrete Service name.
Sources: apps.<app>.services.<ref> -> root services.<ref>.
Usage: include "uchart.serviceName" (dict "root" $ "appKey" $ownerAppOrEmpty "spec" $spec)
*/}}
{{- define "uchart.serviceName" -}}
{{- $ctx := . -}}
{{- $spec := default dict $ctx.spec -}}
{{- $hasName := and (hasKey $spec "name") (ne (get $spec "name" | toString) "") -}}
{{- $hasRef := and (hasKey $spec "ref") (ne (get $spec "ref" | toString) "") -}}
{{- if and $hasName $hasRef -}}
{{- include "uchart.fail" (dict "msg" "service reference must use either 'ref' or 'name', got both") -}}
{{- end -}}
{{- if $hasName -}}
{{- get $spec "name" -}}
{{- else if $hasRef -}}
{{- $ref := get $spec "ref" | toString -}}
{{- $appCfg := fromYaml (include "uchart.getAppCfg" (dict "root" $ctx.root "appKey" $ctx.appKey)) -}}
{{- $appSvcs := get $appCfg "services" | default dict -}}
{{- if and (ne ($ctx.appKey | toString) "") (hasKey $appSvcs $ref) -}}
{{- include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey "name" $ref) -}}
{{- else if hasKey ($ctx.root.Values.services | default dict) $ref -}}
{{- include "uchart.resourceName" (dict "root" $ctx.root "name" $ref) -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "service ref %q does not match any chart-managed service (root services.* or apps.<owner>.services.*)" $ref)) -}}
{{- end -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" "service reference requires 'ref' or 'name'") -}}
{{- end -}}
{{- end -}}

{{/*
Normalize one Service port entry into a native servicePort fragment.
portDef: int | {port, targetPort, protocol, nodePort, appProtocol}
Usage: include "uchart.servicePortEntry" (dict "where" $w "name" $n "def" $d)
*/}}
{{- define "uchart.servicePortEntry" -}}
{{- $ctx := . -}}
{{- $d := $ctx.def -}}
{{- $port := $d -}}
{{- $targetPort := "" -}}
{{- $protocol := "" -}}{{- $nodePort := "" -}}{{- $appProtocol := "" -}}
{{- if kindIs "map" $d -}}
{{- $port = get $d "port" -}}
{{- $targetPort = toString (default "" (get $d "targetPort")) -}}
{{- $protocol = toString (default "" (get $d "protocol")) -}}
{{- $nodePort = get $d "nodePort" -}}
{{- $appProtocol = toString (default "" (get $d "appProtocol")) -}}
{{- end -}}
{{- if eq (toString $port) "" -}}
{{- include "uchart.fail" (dict "msg" (printf "%s: service port %q is missing a numeric 'port'" $ctx.where $ctx.name)) -}}
{{- end -}}
{{- $tp := default $ctx.name $targetPort -}}
- name: {{ $ctx.name }}
  port: {{ $port }}
  targetPort: {{ $tp }}
  {{- with $protocol }}
  protocol: {{ . }}
  {{- end }}
  {{- with $appProtocol }}
  appProtocol: {{ . }}
  {{- end }}
  {{- if and $nodePort (ne (toString $nodePort) "") }}
  nodePort: {{ $nodePort }}
  {{- end }}
{{- end -}}

{{/*
Build a Service spec from normalized configuration (plan §15/§16).
svcCfg keys: ports (map), type, clusterIP, externalName, sessionAffinity,
publishNotReadyAddresses, externalTrafficPolicy, internalTrafficPolicy,
ipFamilies, ipFamilyPolicy, allocateLoadBalancerNodePorts, loadBalancerClass,
selector (explicit map replaces the default stable app selector).
Usage: include "uchart.serviceSpec" (dict "root" $ "appKey" $ownerOrEmpty
       "svc" $svcCfg "defaultSelector" <bool>)
*/}}
{{- define "uchart.serviceSpec" -}}
{{- $ctx := . -}}
{{- $svc := default dict $ctx.svc -}}
{{- $portsYaml := "" -}}
{{- range $pn, $pd := (get $svc "ports" | default dict) -}}
{{- include "uchart.portNameValid" (dict "name" $pn "where" (printf "services.%s.ports" $pn)) -}}
{{- $portsYaml = printf "%s%s\n" $portsYaml (include "uchart.servicePortEntry" (dict "where" (printf "services.%s" $pn) "name" $pn "def" $pd)) -}}
{{- end -}}
type: {{ default "ClusterIP" (get $svc "type") }}
{{- with (get $svc "clusterIP") }}
clusterIP: {{ . }}
{{- end }}
{{- if $portsYaml }}
ports:
  {{- trimSuffix "\n" $portsYaml | nindent 2 }}
{{- end }}
{{- with (get $svc "externalName") }}
externalName: {{ . }}
{{- end }}
{{- with (get $svc "sessionAffinity") }}
sessionAffinity: {{ . }}
{{- end }}
{{- with (get $svc "publishNotReadyAddresses") }}
publishNotReadyAddresses: {{ . }}
{{- end }}
{{- with (get $svc "externalTrafficPolicy") }}
externalTrafficPolicy: {{ . }}
{{- end }}
{{- with (get $svc "internalTrafficPolicy") }}
internalTrafficPolicy: {{ . }}
{{- end }}
{{- with (get $svc "ipFamilies") }}
ipFamilies:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with (get $svc "ipFamilyPolicy") }}
ipFamilyPolicy: {{ . }}
{{- end }}
{{- with (get $svc "allocateLoadBalancerNodePorts") }}
allocateLoadBalancerNodePorts: {{ . }}
{{- end }}
{{- with (get $svc "loadBalancerClass") }}
loadBalancerClass: {{ . }}
{{- end }}
{{- if hasKey $svc "selector" }}
selector:
  {{- $sel := get $svc "selector" -}}
  {{- if $sel }}{{ toYaml $sel | nindent 2 }}{{ else }}{}{{ end }}
{{- else if $ctx.defaultSelector }}
selector:
  {{- include "uchart.selectorLabels" (dict "root" $ctx.root "name" $ctx.appKey) | nindent 2 }}
{{- end }}
{{- end -}}

{{/*
Build a PVC spec from shorthand config (plan §21), applying overrides.spec last.
pvcCfg keys: size, storageClass ("-" disables class), accessMode(s),
volumeMode, selector, dataSource, dataSourceRef, overrides.spec.
Usage: include "uchart.pvcSpec" (dict "root" $ "logicalName" $key "pvc" $cfg)
*/}}
{{- define "uchart.pvcSpec" -}}
{{- $ctx := . -}}
{{- $pvc := default dict $ctx.pvc -}}
{{- $g := default dict $ctx.root.Values.global -}}
{{- $size := get $pvc "size" -}}
{{- if empty $size -}}
{{- include "uchart.fail" (dict "msg" (printf "persistentVolumeClaims.%s: missing size" $ctx.logicalName)) -}}
{{- end -}}
{{- $am := get $pvc "accessModes" -}}
{{- if empty $am -}}{{- $am = get $pvc "accessMode" -}}{{- end -}}
{{- /* accessModes is required by the API server; shorthand claims (incl. implicit Compose volumes) default to ReadWriteOnce unless accessMode(s) or overrides.spec.accessModes set one explicitly */ -}}
{{- if empty $am -}}
{{- $ovSpec := get (default dict (get $pvc "overrides")) "spec" | default dict -}}
{{- if empty (get $ovSpec "accessModes") -}}{{- $am = list "ReadWriteOnce" -}}{{- end -}}
{{- end -}}
{{- $sc := default (default "" $g.storageClass) (toString (default "" (get $pvc "storageClass"))) -}}
{{- $spec := dict -}}
{{- if $am -}}{{- $_ := set $spec "accessModes" (ternary (list $am) $am (kindIs "string" $am)) -}}{{- end -}}
{{- if ne $sc "" -}}{{- $_ := set $spec "storageClassName" (ternary "" $sc (eq $sc "-")) -}}{{- end -}}
{{- $_ := set $spec "resources" (dict "requests" (dict "storage" $size)) -}}
{{- range $f := list "volumeMode" "selector" "dataSource" "dataSourceRef" -}}
{{- if hasKey $pvc $f -}}{{- $_ := set $spec $f (get $pvc $f) -}}{{- end -}}
{{- end -}}
{{- with (get (default dict (get $pvc "overrides")) "spec") -}}
{{- $spec = mergeOverwrite $spec . -}}
{{- end -}}
{{- toYaml $spec -}}
{{- end -}}

{{/*
Build a full PVC document body.
Usage: include "uchart.pvcDoc" (dict "root" $ "name" $fullName
       "logicalName" $key "pvc" $cfg)
*/}}
{{- define "uchart.pvcDocInner" -}}
{{- $ctx := . -}}
{{- $g := default dict $ctx.root.Values.global -}}
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: {{ $ctx.name }}
  namespace: {{ include "uchart.namespace" $ctx.root }}
  labels:
    {{- include "uchart.labels" (dict "root" $ctx.root "name" $ctx.logicalName) | nindent 4 }}
  annotations:
{{- $anns := mergeOverwrite (mustDeepCopy ($g.annotations | default dict)) (default dict (get ($ctx.pvc | default dict) "annotations")) }}
{{- if $anns }}
    {{- toYaml $anns | nindent 4 }}
{{- else }}
    {}
{{- end }}
spec:
  {{- include "uchart.pvcSpec" (dict "root" $ctx.root "logicalName" $ctx.logicalName "pvc" $ctx.pvc) | nindent 2 }}
{{- end -}}
