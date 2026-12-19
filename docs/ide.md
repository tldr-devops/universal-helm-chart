# IDE Integration for universal-app Chart

This document describes how to configure IDE support (VS Code, IntelliJ, etc.) for editing `values.yaml` files targeting this chart.

## JSON Schema Association

The chart provides a JSON Schema at `values.schema.json` that validates:
- Top-level keys and `global` strictly (unknown keys are errors)
- `apps.*`, `compose.*`, and operator-native structures remain open-ended (escape hatches: `overrides`, `patch`, `extraObjects`, raw specs)

### VS Code (YAML extension)

Add to `.vscode/settings.json`:

```json
{
  "yaml.schemas": {
    "./values.schema.json": [
      "**/values*.yaml",
      "**/values-*.yaml",
      "**/values_*.yaml"
    ]
  }
}
```

Or use a modeline in each values file. Paths are relative to the values file. For
this repository's nested `examples/<name>/values.yaml` files, use:

```yaml
# yaml-language-server: $schema=../../values.schema.json
```

For files at the chart root, use `./values.schema.json`. In a consumer
repository, copy the chart's `values.schema.json` alongside the values file (or
adjust the relative path to a local copy); do not rely on a remote URL or a
versioned URL unless you have independently verified it exists and is
maintained.

## VS Code snippets

The repository includes a project snippet file at
[`assets/universal-app.code-snippets`](assets/universal-app.code-snippets).
To use it in another repository, copy it into that repository's `.vscode/`
directory (create the directory if needed), for example:

```console
mkdir -p .vscode
cp /path/to/universal-helm-chart/docs/assets/universal-app.code-snippets .vscode/
```

Alternatively, download the file from the chart repository's source and save it
as `.vscode/universal-app.code-snippets`; no repository setting needs to be
enabled. The snippets have `scope: yaml`, so they are offered in YAML files.
Use the listed prefix to insert each snippet. They assume the chart's `apps`
values interface; the HTTPRoute example also assumes the named Gateway already
exists in the target cluster. The Secret environment-variable example refers to
an existing Kubernetes Secret and intentionally contains no secret value.

Prerequisites: VS Code and a YAML file. For schema validation/completion, also
install the YAML language support extension and configure the schema association
above. Snippets only insert text; they do not install the chart, create a
Gateway or Secret, or validate cluster prerequisites.

### IntelliJ / PyCharm / GoLand

1. Open **Settings → Languages & Frameworks → Schemas and DTDs → JSON Schema Mappings**
2. Add mapping: `values.schema.json` → pattern `**/values*.yaml`

### Language Server (yaml-language-server)

The schema's `$schema: "http://json-schema.org/draft-07/schema#"` and explicit `title`/`description` enable auto-detection when the file is in the workspace root.

## Schema Coverage

The schema validates these **top-level keys** strictly:

| Key | Description |
|-----|-------------|
| `global` | Cluster-wide defaults (imageRegistry, labels, resources, securityContext, scheduling, etc.) |
| `apps` | Workload map (keyed by app name) — **open-ended**, see below |
| `compose` | Compose frontend — **open-ended** |
| `configMaps`, `persistentVolumeClaims`, `services`, `serviceAccounts` | Root-level resource maps — **open-ended** |
| `externalSecrets`, `secretStores`, `clusterSecretStores` | External Secrets Operator resources — **open-ended** |
| `sealedSecrets` | SealedSecret resources — **open-ended** |
| `certificates`, `issuers`, `clusterIssuers` | cert-manager resources — **open-ended** |
| `rbac` | Roles/ClusterRoles/Bindings — strict sub-map |
| `networkPolicies`, `ciliumNetworkPolicies`, `ciliumClusterwideNetworkPolicies` | Network policies — **open-ended** |
| `monitoring` | ServiceMonitors/PodMonitors/PrometheusRules — strict sub-map |
| `argocd` | Applications/ApplicationSets — strict sub-map |
| `extraObjects` | Arbitrary Kubernetes objects — list passthrough |
| `patches` | Release-level JSON Merge/json6902 patches — strict item shape |

### `apps.<name>` — App-level interface (presence enables; no `enabled:` flag)

The schema defines IDE types for established common app keys in `values.schema.json` at `apps.additionalProperties.properties`. The surrounding `apps.additionalProperties: true` preserves Kubernetes-native and other unknown fields, but it does not type every supported app field or catch all app-key typos. Treat these IDE types as completion for the established common interface, not exhaustive validation. See the [generated `apps.<name>.*` reference](#app-workload-common-keys) below.

#### App workload common keys

| Key | Type | Description |
|-----|------|-------------|
| `type` | `string` (enum) | `Deployment` \| `StatefulSet` \| `DaemonSet` \| `Job` \| `CronJob` \| `Pod` (default: `Deployment`) |
| `replicas` | `integer` | Replica count (Deployment/StatefulSet/DaemonSet) |
| `image` | `string` \| `object` | Container image: `"repo:tag"` or `{repository, tag, digest, pullPolicy}` |
| `command` | `array[string]` | Container entrypoint override |
| `args` | `array[string]` | Container command arguments |
| `workingDir` | `string` | Container working directory |
| `ports` | `object` | Named port map (see **Port definition** below) |
| `env` | `object` | Environment variables (scalar, `{value}`, `{secret:{ref,key}}`, `{config:{ref,key}}`, `{fieldRef}`, native `valueFrom`) |
| `envFrom` | `array` | List of `{config:{ref|name}}`, `{secret:{ref|name}}`, or native `configMapRef`/`secretRef` |
| `mounts` | `object` | Named mount map (see **Mount definition** below) |
| `resources` | `object` | Container resources (`limits`, `requests`) |
| `securityContext` | `object` | **Pod-level** securityContext (merged with `global.securityContext`) |
| `containerSecurityContext` | `object` | App-level container defaults, between global defaults and `containers.<name>.securityContext` |
| `probes` | `object` | `{liveness,readiness,startup}` probe objects |
| `lifecycle` | `object` | Container lifecycle hooks (`postStart`, `preStop`) |
| `containers` | `object` | **Explicit** multi-container map (mutually exclusive with implicit `image`/`ports`/etc.) |
| `initContainers` | `object` | Init container map (same schema as `containers`) |
| `volumes` | `object` | Canonical volume map (referenced by `mounts.*.volume.ref`) |
| `services` | `object` | Additional Service resources for this app |
| `configs` | `object` | ConfigMap map (`{data:{...}}` or `{binaryData:{...}}`) |
| `secrets` | `object` | Secret map with provider: `{externalSecret:{...}}` or `{sealedSecret:{...}}` |
| `persistentVolumeClaims` | `object` | PVC map (shorthand `{size,storageClass,accessMode[s]}` or `{ref|name}`) |
| `routes` | `object` | Gateway API routes map (see **Routes interface** below) |
| `autoscaling` | `object` | `{type: HPA|KEDA, minReplicas, maxReplicas, metrics[], ...}` |
| `monitoring` | `object` | `{serviceMonitors:{}, podMonitors:{}, prometheusRules:{}}` |
| `disruptionBudget` | `object` | `{minAvailable\|maxUnavailable}` |
| `networkPolicy` | `object` | `{defaultDeny, ingress[], egress[]}` shorthand |
| `networkPolicies` | `object` | Full NetworkPolicy map |
| `serviceAccount` | `object` | `{annotations:{}}` — generates ServiceAccount |
| `serviceAccountName` | `string` | Explicit ServiceAccount name (overrides generated) |
| `automountServiceAccountToken` | `boolean` | |
| `nodeSelector` | `object` | Pod nodeSelector (deep-merged with global) |
| `tolerations` | `array` | Pod tolerations (replaces global when set) |
| `affinity` | `object` | Pod affinity (replaces global when set) |
| `topologySpreadConstraints` | `array` | Replaces global when set |
| `priorityClassName` | `string` | |
| `runtimeClassName` | `string` | |
| `schedulerName` | `string` | |
| `terminationGracePeriodSeconds` | `integer` | |
| `dnsPolicy` | `string` | |
| `dnsConfig` | `object` | |
| `hostAliases` | `array` | |
| `hostNetwork` | `boolean` | |
| `hostPID` | `boolean` | |
| `hostIPC` | `boolean` | |
| `enableServiceLinks` | `boolean` | |
| `restartPolicy` | `string` | Pod/Job only (`Always`\|`OnFailure`\|`Never`) |
| `annotations` | `object` | Workload metadata annotations |
| `podAnnotations` | `object` | Pod template annotations |
| `overrides` | `object` | `{metadata, workload, pod}` deep-merge patches |
| `extraObjects` | `array` | App-scoped arbitrary objects |
| `patches` | `array` | App-scoped release patches (same shape as root `patches`) |

#### Port definition (`apps.<name>.ports.<portName>`)

| Key | Type | Required | Description |
|-----|------|----------|-------------|
| `containerPort` | `integer` (1–65535) | **yes** | Container port number |
| `protocol` | `string` (enum) | no | `TCP` (default) \| `UDP` \| `SCTP` |
| `appProtocol` | `string` | no | Kubernetes `appProtocol` (e.g. `http`, `grpc`) |
| `servicePort` | `integer` | no | If set, generates a `Service` port mapping to this containerPort |

**Note:** Port names must be valid IANA service names (lowercase alnum/hyphen, max 15 chars, no leading/trailing hyphen). The chart validates this at render time.

#### Mount definition (`apps.<name>.mounts.<mountName>`)

Exactly **one** source must be specified:

| Source | Type | Description |
|--------|------|-------------|
| `pvc` | `object` | `{ref: <pvc-key>}` \| `{name: <literal-claim>}` \| `{size, storageClass?, accessMode?, accessModes?}` (implicit PVC) |
| `config` | `object` | `{ref: <config-key>}` \| `{name: <literal-cm>, key?, defaultMode?, optional?}` |
| `secret` | `object` | `{ref: <secret-key>}` \| `{name: <literal-secret>, key?, defaultMode?, optional?}` |
| `emptyDir` | `object` \| `null` | `{medium: Memory\|HugePages, sizeLimit?}` or `{}` |
| `volume` | `string` \| `object` | Reference to `apps.<name>.volumes.<key>` — `{ref: <volume-key>}` or just `<volume-key>` |
| `raw` | `object` | Native Kubernetes volume source (passthrough: `hostPath`, `nfs`, `projected`, etc.) |

**Common mount fields:**
| Key | Type | Description |
|-----|------|-------------|
| `path` | `string` | **Required.** Absolute container path (must start with `/`) |
| `readOnly` | `boolean` | Default: `true` for single-key file mounts (`config.key`/`secret.key`), else `false` |
| `subPath` | `string` | Sub-path within the volume |
| `subPathExpr` | `string` | Downward API field reference for subPath |

#### Routes interface (`apps.<name>.routes`)

Map keyed by route kind: `http`, `grpc`, `tcp`, `udp`, `tls`.

Each kind contains a **non-empty map** of named routes.

##### Route config (per named route)

| Key | Type | Required | Description |
|-----|------|----------|-------------|
| `parentRefs` | `array[object]` | **yes** | Non-empty list of Gateway references (`name` required; `namespace`, `sectionName`, `kind`, `group`, `port` optional) |
| `hostnames` | `array[string]` | no | HTTP/GRPC/TLS only (rejected for TCP/UDP) |
| `port` | `integer` \| `string` | xor `rules` | **Shorthand:** service port name or number → builds one default rule |
| `backend` | `object` | with `port` | `{service: {ref\|name, port?}}` — only valid with `port` shorthand |
| `rules` | `array[object]` | xor `port` | **Native** rules list (see below) |

##### Native rule (`rules[]`)

| Key | Type | Required | Description |
|-----|------|----------|-------------|
| `matches` | `array` | no | HTTP/GRPC match conditions |
| `filters` | `array` | no | HTTP/GRPC filters |
| `backendRefs` | `array[object]` | **yes** | Non-empty list of backends (see **BackendRef**) |
| `timeouts` | `object` | no | HTTP only |
| `sessionPersistence` | `object` | no | HTTP only |

##### BackendRef (shorthand or native)

**Chart shorthand** (translated to native):
```yaml
backendRefs:
  - service: {ref: <svc-key>}      # chart-managed Service
    port: http                     # service port name or number
    weight: 10                     # optional (0–65535)
  - service: {name: external-svc}  # literal Service name (requires numeric port)
    port: 8443
    weight: 0
```

**Native** (passed through with validation):
```yaml
backendRefs:
  - kind: Service
    name: native-svc
    namespace: other-ns
    port: 443
    weight: 0
```

Allowed native fields: `group`, `kind`, `name`, `namespace`, `port`, `weight`.

#### Image definition (string or object)

| Form | Example |
|------|---------|
| String | `"ghcr.io/org/app:1.2.3"` or `"ghcr.io/org/app@sha256:abc..."` |
| Object | `{repository: "ghcr.io/org/app", tag: "1.2.3", digest: "sha256:abc...", pullPolicy: "IfNotPresent"}` |

Global `imageRegistry` prefixes images without an explicit registry host. Digest wins over tag.

#### Probe definition (`probes.liveness|readiness|startup`)

Native Kubernetes probe object (`httpGet`, `tcpSocket`, `grpc`, `exec`, `periodSeconds`, `timeoutSeconds`, `failureThreshold`, `successThreshold`, `initialDelaySeconds`).

## Negative Fixture Diagnostics

The chart includes **negative test fixtures** under `tests/fixtures/negative/` that assert specific validation error messages. These are run by `./tests/run-tests.sh` and pinned by `renderFailureMessage` in each fixture's `checks.yaml`.

When extending the schema, ensure:
1. New valid values still render (positive fixtures pass)
2. Invalid values still fail with the **same** error messages (negative fixtures pass)
3. The schema does not reject valid structures that the templates accept (passthrough)

Run the quality gate after changes:
```bash
./tests/run-tests.sh
```

## NOTES.txt Interaction

The chart renders `NOTES.txt` (post-install notes) from `templates/NOTES.txt`. Schema changes that add new top-level keys **must not** break the notes template's access to `.Values.*` paths. The notes template currently references:
- `.Values.global.namespace`
- `.Values.apps.*` (iterated)
- `.Values.configMaps.*`, `.Values.persistentVolumeClaims.*`, etc.

If you add a new top-level key, verify `helm template` still renders NOTES.txt without error.
