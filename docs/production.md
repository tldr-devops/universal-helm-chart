# Production readiness and deployment practices

This guide gives a render-focused checklist and compact configuration patterns. It is not a production certification: the chart renders Kubernetes objects, while admission, scheduling, reconciliation, application health, and data recovery depend on your platform and workload. Use the same values and chart version intended for deployment when inspecting output.

## Readiness checklist

Before rollout, verify each item for the target environment:

- **Resources and probes:** set realistic CPU/memory requests and limits; add readiness and startup/liveness probes only when their semantics match the application. A readiness probe controls traffic eligibility, while a liveness failure can restart a container. Confirm paths, ports, startup times, and resource headroom against the actual image.
- **Availability and scaling:** use multiple replicas where the app supports them, spread replicas across suitable failure domains, and set a PodDisruptionBudget (PDB) for voluntary disruptions. PDBs do not create capacity or prevent involuntary outages. HPA requires a working metrics API and resource requests for utilization-based metrics; scaling does not guarantee capacity.
- **Rollouts:** choose a Deployment strategy and `maxSurge`/`maxUnavailable` compatible with available capacity and application compatibility. Set `minReadySeconds` and `progressDeadlineSeconds` deliberately. Render and review candidate manifests; rehearse upgrades and recovery in a representative environment.
- **Security:** apply least-privilege Pod and container security contexts; use a dedicated ServiceAccount and disable token automount when the workload does not need Kubernetes API access. Network policies require a supporting CNI. Validate image provenance and runtime compatibility independently.
- **Secrets:** never put plaintext credentials in values or manifests. Reference existing Secrets or use an installed secret operator. Plan how credential rotation reaches applications; this chart does not restart Pods when an external Secret changes.
- **Storage and migrations:** understand PVC deletion/reclaim behavior, back up important data, and test restore. A Helm rollback restores manifests, not application data or database schema. Use an idempotent, explicitly ordered migration procedure rather than assuming an ordinary Job is a rollout gate.

See [values](values.md) for merge and field behavior, [resources](resources.md) for platform prerequisites and validation limits, [storage](storage.md), [configuration](configuration.md), [GitOps](gitops.md), and [migrations](migrations.md) for task-specific details.

## Example: same app across dev, staging, and prod

The base and overlays below follow the checked-in [`same-app-overlays`](../examples/same-app-overlays/) pattern. Preserve the same app key and supply complete lists when overriding them: Helm replaces lists rather than appending. The sample values demonstrate render intent only; adapt images, namespaces, Gateway, and cluster capacity to your environment.

The snippets on this page are illustrative guidance, not executable fixtures; in particular, they are not the exact values tested by the example catalog. The maintained executable base and overlay files and their assertions are under [`examples/same-app-overlays/`](../examples/same-app-overlays/). The separate `production-deployment` fixtures are also render-only and are not production certification.

Base (`values-base.yaml`):

```yaml
global:
  containerSecurityContext:
    allowPrivilegeEscalation: false
    capabilities:
      drop: [ALL]
apps:
  web:
    image: nginx:1.27
    replicas: 3
    ports:
      http: {containerPort: 8080, servicePort: 80}
    resources:
      requests: {cpu: 250m, memory: 256Mi}
      limits: {cpu: "1", memory: 1Gi}
    probes:
      readiness:
        httpGet: {path: /, port: http}
      liveness:
        httpGet: {path: /, port: http}
    routes:
      http:
        public:
          parentRefs: [{name: public-gateway, namespace: gateway-system, sectionName: https}]
          hostnames: [web.example.com]
          port: http
```

Dev overlay (`values-dev.yaml`):

```yaml
global:
  labels: {environment: development}
apps:
  web:
    replicas: 1
    env: {LOG_LEVEL: debug}
    routes:
      http:
        public:
          hostnames: [web.dev.example.com]
```

Staging overlay (`values-staging.yaml`):

```yaml
global:
  labels: {environment: staging}
apps:
  web:
    replicas: 2
    disruptionBudget: {minAvailable: 1}
    routes:
      http:
        public:
          parentRefs: [{name: staging-gateway, namespace: gateway-system, sectionName: https}]
          hostnames: [web.staging.example.com]
```

Prod overlay (`values-prod.yaml`):

```yaml
global:
  labels: {environment: production}
apps:
  web:
    replicas: 5
    disruptionBudget: {minAvailable: 3}
    autoscaling:
      type: HPA
      minReplicas: 5
      maxReplicas: 20
      metrics:
        - type: Resource
          resource: {name: cpu, target: {type: Utilization, averageUtilization: 70}}
    topologySpreadConstraints:
      - maxSkew: 1
        topologyKey: topology.kubernetes.io/zone
        whenUnsatisfiable: DoNotSchedule
        labelSelector:
          matchLabels: {app.kubernetes.io/name: web}
    routes:
      http:
        public:
          parentRefs: [{name: production-gateway, namespace: gateway-system, sectionName: https}]
          hostnames: [web.example.com]
```

Render and inspect without contacting a cluster (run from repository root):

```console
helm template demo . \
  -f examples/same-app-overlays/values-base.yaml \
  -f examples/same-app-overlays/values-prod.yaml \
  --namespace demo
```

Confirm the rendered replica/scaling bounds, probes, resource requests, PDB selector, topology constraints, and route attachment. These manifests do not prove that the target cluster has the Gateway API/controller, metrics provider, matching zone labels, available capacity, or an application that passes its probes.

## Operational boundaries

- **Readiness and probes:** a successful render only emits probe configuration. Validate endpoint behavior and startup timing with the application; avoid liveness probes that turn temporary dependency failures into restart loops.
- **HA and PDB:** replicas and topology constraints need eligible nodes and capacity. Strict `DoNotSchedule` constraints can leave Pods Pending. A PDB constrains some voluntary evictions; it does not guarantee uptime or protect against node/zone failure.
- **Scaling and rollout:** HPA needs an API/metrics source and sensible requests; HPA may change effective replica count. Rollout settings cannot establish application compatibility or zero downtime. Review resource/capacity implications and test the rendered upgrade.
- **Security and secrets:** chart defaults include `allowPrivilegeEscalation: false` and dropping all capabilities, but do not by themselves establish a secure workload. Container images may need explicit adjustments to run non-root or with a read-only filesystem. The chart generates no plaintext Secrets; protect values and rendered output and use existing secret-management controls.
- **Storage and migrations:** PVC objects are release-tracked unless configured otherwise; uninstall and backing-volume retention have distinct effects. Helm rollback cannot undo data writes or migrations. Use tested backups/restores and runner-side migration ledger/idempotency and explicit sequencing.

## Evidence and limits

The `production-deployment` examples are render fixtures with structural assertions, not live production deployments. Their sample images and platform integrations may be placeholders or require external controllers, APIs, storage classes, metrics, and node labels. `./tests/run-tests.sh examples/production-deployment` checks rendered fixture structure only; it does not verify scheduling, availability, traffic, autoscaling, policy enforcement, or data recovery. Consult [resource validation boundaries](resources.md#validation-and-compatibility-limits) before treating any check as compatibility evidence.
