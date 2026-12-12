{{/*
Logical reference resolution (plan §17):
  ref  -> chart-managed logical resource (resolved to a generated name)
  name -> literal Kubernetes resource name
Resolution order for Secrets:   apps.<app>.secrets.<ref> -> root externalSecrets.<ref> -> root sealedSecrets.<ref>
Resolution order for ConfigMaps: apps.<app>.configs.<ref> -> root configMaps.<ref>
*/}}

{{/*
Resolve a Secret reference spec ({name|ref}) to a concrete Secret name.
Usage: include "uchart.secretName" (dict "root" $ "appKey" $k "spec" $spec)
Fails on unknown refs and on missing/ambiguous specs.
*/}}
{{- define "uchart.secretName" -}}
{{- $ctx := . -}}
{{- $spec := default dict $ctx.spec -}}
{{- $hasName := and (hasKey $spec "name") (ne (get $spec "name" | toString) "") -}}
{{- $hasRef := and (hasKey $spec "ref") (ne (get $spec "ref" | toString) "") -}}
{{- if and $hasName $hasRef -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: secret reference must use either 'ref' or 'name', got both (%v)" $ctx.appKey $spec)) -}}
{{- end -}}
{{- if $hasName -}}
{{- get $spec "name" -}}
{{- else if $hasRef -}}
{{- $ref := get $spec "ref" | toString -}}
{{- $appCfg := fromYaml (include "uchart.getAppCfg" (dict "root" $ctx.root "appKey" $ctx.appKey)) -}}
{{- $appSecrets := get $appCfg "secrets" | default dict -}}
{{- if hasKey $appSecrets $ref -}}
{{- include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey "name" $ref) -}}
{{- else if hasKey ($ctx.root.Values.externalSecrets | default dict) $ref -}}
{{- include "uchart.resourceName" (dict "root" $ctx.root "name" $ref) -}}
{{- else if hasKey ($ctx.root.Values.sealedSecrets | default dict) $ref -}}
{{- include "uchart.resourceName" (dict "root" $ctx.root "name" $ref) -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: secret ref %q does not match any chart-managed secret (apps.%s.secrets.*, externalSecrets.*, sealedSecrets.*)" $ctx.appKey $ref $ctx.appKey)) -}}
{{- end -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: secret reference requires 'ref' or 'name' (%v)" $ctx.appKey $spec)) -}}
{{- end -}}
{{- end -}}

{{/*
Resolve a ConfigMap reference spec ({name|ref}) to a concrete ConfigMap name.
Usage: include "uchart.configMapName" (dict "root" $ "appKey" $k "spec" $spec)
*/}}
{{- define "uchart.configMapName" -}}
{{- $ctx := . -}}
{{- $spec := default dict $ctx.spec -}}
{{- $hasName := and (hasKey $spec "name") (ne (get $spec "name" | toString) "") -}}
{{- $hasRef := and (hasKey $spec "ref") (ne (get $spec "ref" | toString) "") -}}
{{- if and $hasName $hasRef -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: configMap reference must use either 'ref' or 'name', got both (%v)" $ctx.appKey $spec)) -}}
{{- end -}}
{{- if $hasName -}}
{{- get $spec "name" -}}
{{- else if $hasRef -}}
{{- $ref := get $spec "ref" | toString -}}
{{- $appCfg := fromYaml (include "uchart.getAppCfg" (dict "root" $ctx.root "appKey" $ctx.appKey)) -}}
{{- $appConfigs := get $appCfg "configs" | default dict -}}
{{- if hasKey $appConfigs $ref -}}
{{- include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey "name" $ref) -}}
{{- else if hasKey (fromYaml (include "uchart.allConfigMaps" $ctx.root)) $ref -}}
{{- include "uchart.resourceName" (dict "root" $ctx.root "name" $ref) -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: config ref %q does not match any chart-managed configmap (apps.%s.configs.*, configMaps.*)" $ctx.appKey $ref $ctx.appKey)) -}}
{{- end -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: configMap reference requires 'ref' or 'name' (%v)" $ctx.appKey $spec)) -}}
{{- end -}}
{{- end -}}

{{/*
Generic PVC reference resolver. Sources (phase 2+): app persistentVolumeClaims,
mount-inline PVCs, root persistentVolumeClaims.
Usage: include "uchart.pvcName" (dict "root" $ "appKey" $k "spec" $spec)
*/}}
{{- define "uchart.pvcName" -}}
{{- $ctx := . -}}
{{- $spec := default dict $ctx.spec -}}
{{- $hasName := and (hasKey $spec "name") (ne (get $spec "name" | toString) "") -}}
{{- $hasRef := and (hasKey $spec "ref") (ne (get $spec "ref" | toString) "") -}}
{{- if and $hasName $hasRef -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: pvc reference must use either 'ref' or 'name', got both (%v)" $ctx.appKey $spec)) -}}
{{- end -}}
{{- if $hasName -}}
{{- get $spec "name" -}}
{{- else if $hasRef -}}
{{- $ref := get $spec "ref" | toString -}}
{{- $appCfg := fromYaml (include "uchart.getAppCfg" (dict "root" $ctx.root "appKey" $ctx.appKey)) -}}
{{- $appPvcs := get $appCfg "persistentVolumeClaims" | default dict -}}
{{- if hasKey $appPvcs $ref -}}
{{- include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey "name" $ref) -}}
{{- else if hasKey ($ctx.root.Values.persistentVolumeClaims | default dict) $ref -}}
{{- include "uchart.resourceName" (dict "root" $ctx.root "name" $ref) -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: pvc ref %q does not match any chart-managed claim (apps.%s.persistentVolumeClaims.*, persistentVolumeClaims.*)" $ctx.appKey $ref $ctx.appKey)) -}}
{{- end -}}
{{- else -}}
{{- include "uchart.fail" (dict "msg" (printf "apps.%s: pvc reference requires 'ref' or 'name' (%v)" $ctx.appKey $spec)) -}}
{{- end -}}
{{- end -}}

{{/*
Shared service reference resolution (moved here from the removed _ingress.tpl;
kept in the reference-resolution helper per the chart layout convention).
Look up a chart-managed Service config by logical ref.
Returns JSON {name, ports(map), found(bool)}; "default" resolves to the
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
