# Universal Application Helm Chart

[![CI](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/ci.yml/badge.svg)](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/ci.yml)
[![Release](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/release.yml/badge.svg)](https://github.com/tldr-devops/universal-helm-chart/actions/workflows/release.yml)

Deploy one application or a multi-component stack on Kubernetes using a single values file. The chart renders common workloads, Services, configuration, storage, routes, and related resources; it does not install platform controllers or CRDs.

**Get the chart from [GitHub Container Registry (GHCR)](https://github.com/tldr-devops/universal-helm-chart/pkgs/container/charts%2Funiversal-app).** This onboarding uses the published OCI chart and does not require a repository checkout. Examples below use chart version `1.1.0`; replace it with a version visible in GHCR when appropriate.

## Quick start: render before installing

Prerequisites: Helm `>=3.8.0`, access to GHCR (public packages can be pulled anonymously), and a values file. Save this minimal example as `values.yaml`:

```yaml
apps:
  hello:
    image: docker.io/nginx/nginx-unprivileged:1.31.11@sha256:87cd6e890c9addbe788e5d6ca2eeef0d7eef4ae287a26ed8e7c0dce5e8e32087
    ports:
      http: {containerPort: 8080, servicePort: 80}
```

Render locally without contacting a cluster:

```console
helm template hello oci://ghcr.io/tldr-devops/charts/universal-app \
  --version 1.1.0 -f values.yaml --namespace hello
```

Inspect the generated manifests before installing. To install into a cluster (this action changes cluster state), use:

```console
helm install hello oci://ghcr.io/tldr-devops/charts/universal-app \
  --version 1.1.0 -f values.yaml --namespace hello --create-namespace
```

You need cluster credentials and RBAC for the resources enabled in your values. To inspect the release afterward, use `helm status hello --namespace hello`. The chart's default values render no workloads; add values to enable resources. For a private GHCR package, see [registry access](docs/registry.md); do not put credentials in values or command arguments.

## A web application

Add a Service port, ConfigMap-backed file, environment setting, and health probes. Save as `values.yaml`:

```yaml
apps:
  web:
    image: docker.io/nginx/nginx-unprivileged:1.31.11@sha256:87cd6e890c9addbe788e5d6ca2eeef0d7eef4ae287a26ed8e7c0dce5e8e32087
    replicas: 2
    ports:
      http:
        containerPort: 8080
        servicePort: 80
    configs:
      site:
        data:
          index.html: "<h1>It works</h1>"
    mounts:
      site:
        path: /usr/share/nginx/html/index.html
        config:
          ref: site
          key: index.html
    probes:
      readiness:
        httpGet: {path: /, port: http}
```

Render with the same `helm template` command above. `ref` names a chart-managed resource; use `name` for a literal existing Kubernetes resource. See [values](docs/values.md) and [configuration recipes](docs/configuration.md) for details.

## Multiple applications or components

Each key under `apps` describes a workload. This example creates two Deployments:

```yaml
apps:
  frontend:
    image: docker.io/nginx/nginx-unprivileged:1.31.11@sha256:87cd6e890c9addbe788e5d6ca2eeef0d7eef4ae287a26ed8e7c0dce5e8e32087
    ports:
      http: {containerPort: 8080, servicePort: 80}
  worker:
    image: busybox:1.36
    command: ["sh", "-c", "while true; do sleep 3600; done"]
```

For multiple containers in one Pod, use the `containers` map instead of app-level container shorthand; do not combine both forms. See [values and merge precedence](docs/values.md) and the [example catalog](examples/README.md).

## Configuration and Secret references

ConfigMaps can be declared inline and mounted or referenced by environment variables. Reference an already-created Secret by name; this example contains no secret value:

```yaml
apps:
  api:
    image: ghcr.io/example/api:1.4
    env:
      LOG_LEVEL: info
      DB_PASSWORD:
        secret:
          name: existing-db-credentials
          key: password
    configs:
      settings:
        data:
          app.yaml: "mode: production"
    mounts:
      settings:
        path: /etc/example/app.yaml
        config: {ref: settings, key: app.yaml}
```

The named Secret must already exist in the workload namespace. The chart does not generate plaintext Secrets. ExternalSecret and SealedSecret resources are available when their external operators and CRDs are installed; see [configuration](docs/configuration.md) and [resource prerequisites](docs/resources.md).

## Persistent storage (PVC)

This example asks the cluster's storage provisioner for a 1 GiB claim:

```yaml
apps:
  data-app:
    image: nginx:1.27
    mounts:
      data:
        path: /data
        pvc:
          size: 1Gi
```

A suitable default StorageClass or configured class/provisioner is needed for the claim to bind. PVC deletion and backing-data retention depend on Helm and the platform's reclaim policy; back up important data and read the [storage lifecycle guidance](docs/storage.md) before uninstalling.

## Jobs and scheduled Jobs

One-off Job:

```yaml
apps:
  migrate:
    type: Job
    image: busybox:1.36
    command: ["sh", "-c", "echo migration-placeholder"]
    backoffLimit: 2
    ttlSecondsAfterFinished: 3600
```

Scheduled CronJob:

```yaml
apps:
  report:
    type: CronJob
    image: busybox:1.36
    schedule: "0 2 * * *"
    command: ["sh", "-c", "echo report-placeholder"]
    concurrencyPolicy: Forbid
```

These commands are illustrative placeholders, not migrations or reports. Workload execution depends on the image and cluster. See the [Job example](examples/job/values.yaml) and [values reference](docs/values.md).

## Gateway API route

This values file renders an HTTPRoute attached to an existing Gateway:

```yaml
apps:
  web:
    image: docker.io/nginx/nginx-unprivileged:1.31.11@sha256:87cd6e890c9addbe788e5d6ca2eeef0d7eef4ae287a26ed8e7c0dce5e8e32087
    ports:
      http: {containerPort: 8080, servicePort: 80}
    routes:
      http:
        public:
          parentRefs:
            - {name: public-gateway, namespace: gateway-system, sectionName: https}
          hostnames: [web.example.com]
          port: http
```

The cluster must provide the relevant Gateway API CRDs, a GatewayClass, Gateway, and compatible controller. The chart creates none of these. Rendering does not confirm route acceptance; check route status in the cluster. See [networking](docs/networking.md) and [supported APIs](docs/resources.md).

## Compose-compatible input

For a small Compose-style definition, the chart can normalize supported fields into Kubernetes resources:

```yaml
compose:
  services:
    web:
      image: nginx:1.27
      ports: ["8080:80"]
    cache:
      image: redis:7
      expose: ["6379"]
```

Use the same `helm template` command to inspect output. This is not a Docker Compose runtime: unsupported Compose semantics are rejected, and Kubernetes-specific behavior may need `x-kubernetes` extensions. See [Compose contract and limitations](docs/compose.md).

## Release management

Use a pinned chart version for repeatable operations. Review rendered changes before upgrading a release:

```console
helm template hello oci://ghcr.io/tldr-devops/charts/universal-app \
  --version 1.1.0 -f values.yaml --namespace hello
helm upgrade hello oci://ghcr.io/tldr-devops/charts/universal-app \
  --version 1.1.0 -f values.yaml --namespace hello
```

The chart's release workflow is tag-driven: the `Chart.yaml` version must match the `vX.Y.Z` tag; a release packages and publishes the OCI chart. Review [upgrade guidance](docs/upgrades.md) and [resource and platform boundaries](docs/resources.md#validation-and-compatibility-limits) before changing versions. Helm rollback restores a prior release revision's manifests, not application data.

## Advanced documentation

- **Configure values:** [Values and overlays](docs/values.md) · [Generated schema inventory](docs/values-schema-reference.md) · [IDE setup and snippets](docs/ide.md)
- **Plan workloads:** [Production readiness and practices](docs/production.md) · [Storage lifecycle](docs/storage.md) · [Networking](docs/networking.md) · [Configuration and secret references](docs/configuration.md)
- **Integrate:** [Resource/API prerequisites and validation limits](docs/resources.md) · [GitOps](docs/gitops.md) · [Compose migration](docs/compose.md)
- **Operate safely:** [Troubleshooting](docs/troubleshooting.md) · [Upgrades and rollback](docs/upgrades.md) · [Database migrations](docs/migrations.md)
- **Contribute:** [Examples](examples/README.md) · run `./tests/run-tests.sh` from a checkout
- **Get the artifact:** [GHCR registry access](docs/registry.md)

## Troubleshooting and feedback

Start with the [troubleshooting guide](docs/troubleshooting.md) and inspect `helm template` output for the exact values and chart version you use. For a reproducible issue or feedback, use [GitHub Issues](https://github.com/tldr-devops/universal-helm-chart/issues) and include a minimal, sanitized values example, chart/Helm versions, the command and relevant error or rendered excerpt. Remove credentials, Secret data, personal or production data, private registry details, and internal hostnames before posting. Issues are a feedback channel; no response time or support commitment is implied.

See [GitHub Releases](https://github.com/tldr-devops/universal-helm-chart/releases) for published chart versions and release notes.

## Development

For chart contributors, run the quality gate from a repository checkout:

```console
./tests/run-tests.sh
./tests/quickstart-smoke.sh
```

The first command lints and renders examples and runs assertions; the second checks checkout/package render parity using the deployment fixture. Neither proves runtime readiness or controller behavior. Releases are published by the tag-driven workflow described above.

## License

Apache-2.0 — see [LICENSE](LICENSE).
