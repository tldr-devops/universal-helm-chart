# Compose → chart migration (UX-024)

This document owns the Compose-to-universal-helm-chart migration story. It pairs a
realistic, interacting Compose source with its chart-native migration, shows the
render-asserted result, documents every semantic difference, and adds a Gateway
API overlay. Nothing here claims runtime/install behaviour: the gate asserts
`helm template` output only (see [asserted render](#5-asserted-render-no-runtime-claim)). Images
are a mix of public fixtures (`nginx`, `redis`) and a render-only placeholder
(`ghcr.io/example/api:1.4`).

## 1. Compose source (before)

`docker-compose.yml` — three services: a frontend `web`, an `api` configured
with a Redis host, and a `cache` (Redis). `web` has a Compose healthcheck.
`depends_on` expresses startup intent but has no chart equivalent (see §3).

```yaml
services:
  web:
    image: nginx:1.27
    ports:
      - "8080:80"
    volumes:
      - cache:/var/cache/nginx
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:80"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 10s
    # depends_on is Compose-only; dropped in the chart (see §3).

  api:
    image: ghcr.io/example/api:1.4          # render-only placeholder image
    entrypoint: ["/app/server"]
    command: ["--port=9090"]
    user: "1000:1000"
    expose:
      - 9090/tcp
    environment:
      LOG_LEVEL: info
      DB_HOST: demo-cache # for the documented `demo` release
    volumes:
      - api-data:/data
    deploy:
      replicas: 2
      resources:
        limits:
          memory: 256Mi

  cache:
    image: redis:7
    expose:
      - 6379/tcp
    volumes:
      - redis-data:/data

# Each named volume is distinct; api and cache do not share a volume.
volumes:
  cache: {}
  api-data: {}
  redis-data: {}
```

## 2. Chart migration (after)

`examples/compose-migration/values.yaml` expresses the same application through
the chart's Compose frontend (`compose:`), which normalizes into the identical
internal model as `apps.*` and renders through the shared pipeline.

```yaml
compose:
  services:
    web:
      image: nginx:1.27
      ports:
        - "8080:80"
      volumes:
        - cache:/var/cache/nginx
      healthcheck:
        test: ["CMD", "curl", "-f", "http://localhost:80"]
        interval: 30s
        timeout: 5s
        retries: 3
        start_period: 10s

    api:
      image: ghcr.io/example/api:1.4          # render-only placeholder image
      entrypoint: ["/app/server"]
      command: ["--port=9090"]
      user: "1000:1000"
      expose:
        - 9090/tcp
      environment:
        LOG_LEVEL: info
        DB_HOST: demo-cache # targets Service `demo-cache` for release `demo`
      volumes:
        - api-data:/data
      deploy:
        replicas: 2
        resources:
          limits:
            memory: 256Mi

    cache:
      image: redis:7
      expose:
        - 6379/tcp
      volumes:
        - redis-data:/data

  volumes:
    cache: {}
    api-data: {}
    redis-data: {}
```

Render gate (from chart root, no cluster):

```bash
helm template demo examples/compose-migration -f examples/compose-migration/values.yaml \
  --namespace demo-ns > /tmp/compose-migration.yaml
```

The example ships `examples/compose-migration/checks.yaml` and is covered by
`./tests/run-tests.sh examples/compose-migration` (helm lint + template +
structural assertions). See §5 for the exact assertions.

## 3. Documented differences (Compose → chart)

| Compose concept | Chart behaviour | Migration notes |
|---|---|---|
| `depends_on` | **Not supported** — fails rendering | No startup ordering in K8s Pods; replace with native readiness (`probes.readiness`) or init containers. Kept out of the migration intentionally. |
| `links` | Not supported | Inter-service DNS is provided by the automatic Service per published port. |
| `build`, `extends`, `profiles`, `networks`, `network_mode`, `ipc`, `pid`, `devices` | Not supported | Fail rendering; express via `x-kubernetes:` or native `apps.*`. |
| Bind mounts (`/host/path:/cont`) | Rejected | Use named volumes (→ implicit PVC), anonymous volumes (→ emptyDir), or the `apps.*` API. |
| `ports: "host:container"` | Publishes → automatic Service + named container port | `8080:80` → container port `80` named `t80`, Service `demo-web` port `8080→t80`. |
| `expose: "9090/tcp"` | Container port only (no host publish) | Service port equals container port (`9090`). |
| Named volumes | Implicit PVC, `10Gi`, `ReadWriteOnce` | `web`'s `cache` → PVC `demo-web-cache`, `api-data` → `demo-api-api-data`, `redis-data` → `demo-cache-redis-data`; `api` and `cache` use distinct `api-data` and `redis-data` volumes (PVCs are per service). |
| Anonymous volumes | `emptyDir` | Not used in this migration. |
| `healthcheck` → `livenessProbe` | `interval`→`periodSeconds`, `timeout`→`timeoutSeconds`, `retries`→`failureThreshold`, `start_period`→`initialDelaySeconds` (integer seconds or `h`/`m`/`s`) | Web probe: `curl -f http://localhost:80`, 30s/5s/3/10s. |
| `user: "1000:1000"` | Pod `securityContext.runAsUser`/`runAsGroup` | Applied to the workload pod spec. |
| `environment` (map) | Scalar `env` per key | `LOG_LEVEL=info`, `DB_HOST=demo-cache` targets the generated Service for release `demo`. If the release name changes, update `DB_HOST` to the generated `<release>-cache` Service name; the value is intentionally specific to `demo`. |
| `deploy.replicas` / `deploy.resources` | `replicas` / `resources.limits`/`requests` | `api`: 2 replicas, memory limit `256Mi`. |
| `restart: "no" | "on-failure"` | Honoured for Job/CronJob/Pod; ignored for controllers | Not used here (all Deployments). |
| `configs` (inline `content`) | ConfigMap file mounts | Not used here; see `examples/compose`. |
| `secrets` | External cluster Secrets only; inline `content` forbidden | Not used here; no plaintext secret generation anywhere. |
| `x-kubernetes:` | Deep-merge escape hatch onto the app config | Used in §4 for the Gateway overlay. |
| Workload type | Default `Deployment`; `x-kubernetes.type` overrides | All three services are Deployments here. |

## 4. Gateway API overlay (feasible)

The chart renders Routes only — it never creates a `Gateway`, `GatewayClass`, or
the Gateway API CRDs. A pre-existing Gateway in the cluster is required. The
Compose frontend carries routes through `x-kubernetes.routes`, which deep-merges
onto the app config and behaves identically to `apps.<name>.routes.*`.

Overlaying an `HTTPRoute` on `web` that attaches to a Gateway `gw` in
`gateway-system` and routes `t80` (published port 8080) to the `demo-web`
Service:

```yaml
compose:
  services:
    web:
      image: nginx:1.27
      ports:
        - "8080:80"
      x-kubernetes:
        routes:
          http:
            public:
              parentRefs:
                - name: gw
                  namespace: gateway-system
                  sectionName: https
              port: t80
```

Rendered result (asserted by `examples/compose-routes`, same mechanism):

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: demo-web-public
spec:
  parentRefs:
    - name: gw
      namespace: gateway-system
      sectionName: https
  rules:
    - backendRefs:
        - name: demo-web
          port: 8080
```

Platform precondition (not asserted here): `gateway.networking.k8s.io` CRDs, a
`GatewayClass`, and a `Gateway` whose listeners match `parentRefs[].sectionName`
must already exist. Helm cannot verify the Gateway's existence; confirm
`kubectl get httproute demo-web-public` status `Accepted` in the cluster.

## 5. Asserted render (no runtime claim)

`examples/compose-migration/checks.yaml` asserts, on `helm template demo ...` output:

- 3 `Deployment`s (`demo-web`, `demo-api`, `demo-cache`) with image, command,
  args, `runAsUser`/`runAsGroup`, env, resources, port names/containerPorts,
  and the web `livenessProbe` (30s/5s/3/10s).
- 3 automatic `Service`s (`demo-web` `8080→t80`, `demo-api` `9090→t9090`,
  `demo-cache` `6379→t6379`).
- 3 implicit PVCs (`demo-web-cache`, `demo-api-api-data`, `demo-cache-redis-data`),
  `10Gi`, `ReadWriteOnce`.
- Container securityContext hardening present (`allowPrivilegeEscalation:false`).

Nothing in this document or the example claims the image runs, that the
healthcheck passes against a live endpoint, or that the chart installs in a
cluster. The `api` image (`ghcr.io/example/api:1.4`) is a render-only
placeholder; an actual install needs a real image and a default StorageClass for
the implicit PVCs. Verification is limited to rendered YAML structure.

## 6. Run the gate

From the chart root:

```bash
./tests/run-tests.sh examples/compose-migration
```

This runs `helm lint`, `helm template`, and the `checks.py` structural
assertions over the rendered manifest. It needs only `helm` and `python3` +
PyYAML; no cluster, no credentials, no host installation.
