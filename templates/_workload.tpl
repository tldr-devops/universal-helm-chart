{{/*
Shared workload document pieces + overrides application (plan §46, §47).
*/}}

{{/*
Object metadata block for any generated resource.
Usage: include "uchart.objectMeta" (dict "root" $ "name" <fullname>
       "logicalName" <app-or-resource-key> "component" <optional>
       "annotations" <optional extra annotations map>)
*/}}
{{- define "uchart.objectMeta" -}}
{{- $ctx := . -}}
{{- $g := default dict $ctx.root.Values.global -}}
name: {{ $ctx.name }}
namespace: {{ include "uchart.namespace" $ctx.root }}
labels:
  {{- include "uchart.labels" (dict "root" $ctx.root "name" $ctx.logicalName "component" $ctx.component) | nindent 2 }}
annotations:
{{- $anns := mergeOverwrite (mustDeepCopy ($g.annotations | default dict)) ($ctx.annotations | default dict) }}
{{- if $anns }}
  {{- toYaml $anns | nindent 2 }}
{{- else }}
  {}
{{- end }}
{{- end -}}

{{/*
Pod template metadata: stable selector labels + full standard labels.
Usage: include "uchart.podTemplateMeta" (dict "root" $ "logicalName" $k
       "annotations" <podAnnotations>)
*/}}
{{- define "uchart.podTemplateMeta" -}}
{{- $ctx := . -}}
labels:
  {{- include "uchart.selectorLabels" (dict "root" $ctx.root "name" $ctx.logicalName) | nindent 2 }}
  {{- include "uchart.labels" (dict "root" $ctx.root "name" $ctx.logicalName) | nindent 2 }}
annotations:
{{- $anns := default dict $ctx.annotations }}
{{- if $anns }}
  {{- toYaml $anns | nindent 2 }}
{{- else }}
  {}
{{- end }}
{{- end -}}

{{/*
Apply overrides to an assembled workload document (deep merge, lists replace):
  overrides.metadata -> metadata
  overrides.workload -> spec            (Pod: spec)
  overrides.pod      -> spec.template.spec   (Job: same; CronJob: jobTemplate.spec.template.spec; Pod: spec)
Usage: include "uchart.applyOverrides" (dict "root" $ "cfg" $cfg "kind" $kind
       "doc" <$yaml-of-assembled-doc>)
Returns YAML of the final document.
*/}}
{{- define "uchart.applyOverrides" -}}
{{- $ctx := . -}}
{{- $ov := get ($ctx.cfg | default dict) "overrides" | default dict -}}
{{- $doc := fromYaml $ctx.doc -}}
{{- if not (empty $ov) -}}
  {{- with (get $ov "metadata") -}}
    {{- $_ := set $doc "metadata" (mergeOverwrite (mustDeepCopy (get $doc "metadata")) .) -}}
  {{- end -}}
  {{- $spec := get $doc "spec" -}}
  {{- if eq $ctx.kind "Pod" -}}
    {{- with (get $ov "workload") -}}
      {{- $_ := set $doc "spec" (mergeOverwrite (mustDeepCopy $spec) .) -}}
    {{- end -}}
    {{- with (get $ov "pod") -}}
      {{- $_ := set $doc "spec" (mergeOverwrite (mustDeepCopy (get $doc "spec")) .) -}}
    {{- end -}}
  {{- else -}}
    {{- with (get $ov "workload") -}}
      {{- $_ := set $doc "spec" (mergeOverwrite (mustDeepCopy $spec) .) -}}
    {{- end -}}
    {{- with (get $ov "pod") -}}
      {{- $spec2 := get $doc "spec" -}}
      {{- if eq $ctx.kind "CronJob" -}}
        {{- $jobTpl := get (get $spec2 "jobTemplate") "spec" | get "template" -}}
        {{- $_ := set $jobTpl "spec" (mergeOverwrite (mustDeepCopy (get $jobTpl "spec")) .) -}}
      {{- else -}}
        {{- $tpl := get $spec2 "template" -}}
        {{- $_ := set $tpl "spec" (mergeOverwrite (mustDeepCopy (get $tpl "spec")) .) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- toYaml $doc -}}
{{- end -}}

{{/*
Pick a subset of keys from a config map (used for workload-specific fields).
Usage: fromYaml (include "uchart.pick" (dict "cfg" $cfg "fields" (list ...)))
*/}}
{{- define "uchart.pick" -}}
{{- $out := dict -}}
{{- $cfg := .cfg -}}
{{- range $f := .fields -}}
{{- if hasKey $cfg $f -}}
{{- $_ := set $out $f (get $cfg $f) -}}
{{- end -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/*
Assemble + render one workload document of a templated kind
(Deployment/StatefulSet/DaemonSet/Job).
Usage: include "uchart.templatedWorkload" (dict
  "root" $ "appKey" $k "cfg" $cfg "kind" $kind "apiVersion" $av
  "specExtra" <map of type-specific top-level spec fields>
  "podSpecExtra" <optional map merged into template.spec, e.g. restartPolicy>)
IMPORTANT: callers must keep a literal newline between the "---" separator and
the first template action, otherwise the separator glues to the document.
*/}}
{{- define "uchart.templatedWorkload" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- $doc := dict -}}
{{- $_ := set $doc "apiVersion" $ctx.apiVersion -}}
{{- $_ := set $doc "kind" $ctx.kind -}}
{{- $_ := set $doc "metadata" (fromYaml (include "uchart.objectMeta" (dict "root" $ctx.root "name" (include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey)) "logicalName" $ctx.appKey "component" $ctx.appKey "annotations" (get $cfg "annotations")))) -}}
{{- $merged := dict -}}
{{- /* Job: omit the stable chart selector by default — the Job controller generates a unique selector (batch.kubernetes.io/controller-uid) and the API server rejects a chart selector unless manualSelector is set. Emit it only for an explicit manualSelector opt-in. Deployment/StatefulSet/DaemonSet always keep their selector. */ -}}
{{- if or (ne $ctx.kind "Job") (get $cfg "manualSelector") -}}
{{- $_ := set $merged "selector" (dict "matchLabels" (fromYaml (include "uchart.selectorLabels" (dict "root" $ctx.root "name" $ctx.appKey)))) -}}
{{- end -}}
{{- $anns := mustDeepCopy (default dict (get $cfg "podAnnotations")) -}}
{{- $ck := include "uchart.configChecksum" (dict "root" $ctx.root "appKey" $ctx.appKey "cfg" $cfg) -}}
{{- if $ck }}{{- $_ := set $anns "checksum/config" $ck }}{{- end -}}
{{- $tplMeta := dict "metadata" (fromYaml (include "uchart.podTemplateMeta" (dict "root" $ctx.root "logicalName" $ctx.appKey "annotations" $anns))) -}}
{{- $podSpec := fromYaml (include "uchart.podSpec" (dict "root" $ctx.root "appKey" $ctx.appKey "cfg" $cfg "kind" $ctx.kind)) -}}
{{- $podSpec = mergeOverwrite $podSpec ($ctx.podSpecExtra | default dict) -}}
{{- $_ := set $tplMeta "spec" $podSpec -}}
{{- $_ := set $merged "template" $tplMeta -}}
{{- $finalSpec := mergeOverwrite $merged (mustDeepCopy ($ctx.specExtra | default dict)) -}}
{{- with (get $ctx "volumeClaimTemplates") -}}
{{- if not (empty .) -}}{{- $_ := set $finalSpec "volumeClaimTemplates" . -}}{{- end -}}
{{- end -}}
{{- $_ := set $doc "spec" $finalSpec -}}
{{- include "uchart.finalize" (dict "root" $ctx.root "kind" $ctx.kind
      "logicalName" $ctx.appKey "appKey" $ctx.appKey
      "doc" (include "uchart.applyOverrides" (dict "root" $ctx.root "cfg" $cfg "kind" $ctx.kind "doc" (toYaml $doc)))) -}}
{{- end -}}

{{/*
Render StatefulSet volumeClaimTemplates from shorthand map (plan 8/21).
Usage: include "uchart.volumeClaimTemplates" (dict "root" $ "appKey" $k
       "vct" $volumeClaimTemplatesCfg)
*/}}
{{- define "uchart.volumeClaimTemplates" -}}
{{- $ctx := . -}}
{{- range $vn, $vcfg := ($ctx.vct | default dict) }}
- metadata:
    name: {{ $vn }}
  spec:
    {{- include "uchart.pvcSpec" (dict "root" $ctx.root "logicalName" $vn "pvc" $vcfg) | nindent 4 }}
{{- end }}
{{- end -}}

{{/*
Assemble + render one CronJob document.
Usage: include "uchart.cronjobDoc" (dict "root" $ "appKey" $k "cfg" $cfg)
*/}}
{{- define "uchart.cronjobDoc" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- $doc := dict -}}
{{- $_ := set $doc "apiVersion" "batch/v1" -}}
{{- $_ := set $doc "kind" "CronJob" -}}
{{- $_ := set $doc "metadata" (fromYaml (include "uchart.objectMeta" (dict "root" $ctx.root "name" (include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey)) "logicalName" $ctx.appKey "component" $ctx.appKey "annotations" (get $cfg "annotations")))) -}}
{{- $spec := fromYaml (include "uchart.pick" (dict "cfg" $cfg "fields" (list "schedule" "timeZone" "concurrencyPolicy" "startingDeadlineSeconds" "suspend" "successfulJobsHistoryLimit" "failedJobsHistoryLimit"))) -}}
{{- /* jobTemplate: embedded Job fields (sibling of template) + pod template */ -}}
{{- $podSpec := fromYaml (include "uchart.podSpec" (dict "root" $ctx.root "appKey" $ctx.appKey "cfg" $cfg "kind" "Job")) -}}
{{- $jspec := fromYaml (include "uchart.pick" (dict "cfg" $cfg "fields" (list "backoffLimit" "completions" "parallelism" "completionMode" "ttlSecondsAfterFinished" "activeDeadlineSeconds"))) -}}
{{- $anns := mustDeepCopy (default dict (get $cfg "podAnnotations")) -}}
{{- $ck := include "uchart.configChecksum" (dict "root" $ctx.root "appKey" $ctx.appKey "cfg" $cfg) -}}
{{- if $ck }}{{- $_ := set $anns "checksum/config" $ck }}{{- end -}}
{{- $tpl := dict
      "metadata" (fromYaml (include "uchart.podTemplateMeta" (dict "root" $ctx.root "logicalName" $ctx.appKey "annotations" $anns)))
      "spec" $podSpec -}}
{{- $_ := set $jspec "template" $tpl -}}
{{- $_ := set $spec "jobTemplate" (dict "spec" $jspec) -}}
{{- $_ := set $doc "spec" $spec -}}
{{- include "uchart.finalize" (dict "root" $ctx.root "kind" "CronJob"
      "logicalName" $ctx.appKey "appKey" $ctx.appKey
      "doc" (include "uchart.applyOverrides" (dict "root" $ctx.root "cfg" $cfg "kind" "CronJob" "doc" (toYaml $doc)))) -}}
{{- end -}}

{{/*
Assemble + render one bare Pod document.
Usage: include "uchart.podDoc" (dict "root" $ "appKey" $k "cfg" $cfg)
*/}}
{{- define "uchart.podDoc" -}}
{{- $ctx := . -}}
{{- $cfg := default dict $ctx.cfg -}}
{{- $doc := dict -}}
{{- $_ := set $doc "apiVersion" "v1" -}}
{{- $_ := set $doc "kind" "Pod" -}}
{{- $_ := set $doc "metadata" (fromYaml (include "uchart.objectMeta" (dict "root" $ctx.root "name" (include "uchart.resourceName" (dict "root" $ctx.root "app" $ctx.appKey)) "logicalName" $ctx.appKey "component" $ctx.appKey "annotations" (get $cfg "annotations")))) -}}
{{- $_ := set $doc "spec" (fromYaml (include "uchart.podSpec" (dict "root" $ctx.root "appKey" $ctx.appKey "cfg" $cfg "kind" "Pod"))) -}}
{{- include "uchart.finalize" (dict "root" $ctx.root "kind" "Pod"
      "logicalName" $ctx.appKey "appKey" $ctx.appKey
      "doc" (include "uchart.applyOverrides" (dict "root" $ctx.root "cfg" $cfg "kind" "Pod" "doc" (toYaml $doc)))) -}}
{{- end -}}
