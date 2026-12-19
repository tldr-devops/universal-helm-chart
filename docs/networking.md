# Networking Recipes

Network traffic patterns for the Universal Helm Chart: Gateway API routing,
Service exposure types, internal DNS, and scoped NetworkPolicy.

This document covers [`examples/networking-recipes/`](../examples/networking-recipes/).
Render the example with:

```console
helm template demo . -f examples/networking-recipes/values.yaml --namespace demo-ns
```

## Gateway API routes

The chart renders Routes only — it never creates `Gateway`, `GatewayClass`, or
the Gateway API CRDs. Every route requires a non-empty `parentRefs` list naming
pre-existing Gateways. Confirm Gateway acceptance cluster-side
(`kubectl describe httproute …`, status `Accepted`) — Helm cannot verify that a
named Gateway exists.

### HTTPS attachment

Attach a route to a TLS-terminating Gateway listener via
`parentRefs[].sectionName`:

```yaml
apps:
  frontend:
    routes:
      http:
        public-https:
          parentRefs:
            - name: public-gateway
              namespace: gateway-system
              sectionName: https
          hostnames:
            - app.example.com
          port: http
```

`sectionName: https` selects the Gateway's HTTPS listener. The chart creates no
Gateway or TLS certificate — the platform must provide a Gateway with an `https`
listener and a certificate for `app.example.com`.

### Path-based routing

Use native `rules[]` with `matches[]` for path matching:

```yaml
          rules:
            - matches:
                - path:
                    type: PathPrefix
                    value: /api/v1
              filters:
                - type: RequestHeaderModifier
                  requestHeaderModifier:
                    add:
                      - name: X-API-Version
                        value: "v1"
              backendRefs:
                - service:
                    ref: default
                  port: http
                  weight: 100
```

### Weighted routing (canary)

Multiple `backendRefs` with `weight` split traffic:

```yaml
          rules:
            - matches:
                - path:
                    type: PathPrefix
                    value: /
              backendRefs:
                - service:
                    ref: default
                  port: http
                  weight: 90
                - service:
                    ref: canary-svc
                  port: http
                  weight: 10
```

`weight: 0` is preserved and valid.

### gRPC, TCP, UDP, TLS routes

Non-HTTP protocols use their respective route kinds:

```yaml
apps:
  backend:
    routes:
      grpc:
        grpc-api:
          parentRefs:
            - name: grpc-gateway
              namespace: gateway-system
              sectionName: grpc
          rules:
            - matches:
                - method:
                    type: Exact
                    service: api.v1.UserService
                    method: GetUser
              backendRefs:
                - service:
                    ref: default
                  port: grpc
      tcp:
        database:
          parentRefs:
            - name: tcp-gateway
              namespace: gateway-system
              sectionName: postgres
          rules:
            - backendRefs:
                - service:
                    ref: db-svc
                  port: postgres
      udp:
        syslog:
          parentRefs:
            - name: udp-gateway
          rules:
            - backendRefs:
                - name: external-syslog
                  port: 514
      tls:
        tls-passthrough:
          parentRefs:
            - name: tls-gateway
          hostnames:
            - tls.example.com
          rules:
            - backendRefs:
                - service:
                    ref: default
                  port: http
```

All five Route kinds render as `gateway.networking.k8s.io/v1`. TCPRoute,
UDPRoute, and TLSRoute CRDs must nevertheless be included in the appropriate
experimental bundle for the chosen Gateway API release; the served GVK version
does not identify the CRD installation channel. A cluster with only
`v1alpha2`-served CRDs is incompatible: upgrade the external CRDs and controller
before enabling these route kinds. Controller implementation support is
external and is not established by rendering. `hostnames` is invalid on
TCP/UDP routes.

### Cross-namespace backendRefs

Use native backendRef form (not the `service:` shorthand) when the backend is
in another namespace — `namespace` is not a valid field on the shorthand:

```yaml
              backendRefs:
                - kind: Service
                  name: external-backend
                  namespace: external-ns
                  port: 8080
```

Chart-managed backends use `service: {ref: <logical>}` and resolve to generated
Service names (`<release>-<app>-<key>`). Literal services use
`service: {name: <literal>}` and require a numeric `port`.

## Service types and internal DNS

Root `services:` and app-local `apps.<name>.services:` create `Service` objects.
Supported types: `ClusterIP` (default), `Headless` (`clusterIP: None`),
`NodePort`, `LoadBalancer`, `ExternalName`.

```yaml
services:
  internal-api:          # ClusterIP — internal-only
    type: ClusterIP
    ports:
      http: {port: 80, targetPort: 8080}
    selector:
      app.kubernetes.io/name: backend

  headless-db:           # Headless — direct pod access
    type: ClusterIP
    clusterIP: None
    ports:
      postgres: {port: 5432, targetPort: 5432}

  nodeport-web:          # NodePort — external access without cloud LB
    type: NodePort
    ports:
      http: {port: 80, targetPort: 8080, nodePort: 30080}

  lb-api:                # LoadBalancer — cloud-provider LB
    type: LoadBalancer
    ports:
      http: {port: 80, targetPort: 8080}

  external-db:           # ExternalName — DNS CNAME to external service
    type: ExternalName
    externalName: mydb.example.cloud.provider.com
    ports:
      postgres: {port: 5432}
```

Internal DNS follows `<service>.<namespace>.svc.cluster.local`. Selectors use
stable labels (`app.kubernetes.io/name` + `/instance`) and never change across
upgrades.

## NetworkPolicy

Scoped NetworkPolicies restrict pod-to-pod traffic. Presence-enables; no
`enabled:` flag.

```yaml
networkPolicies:
  deny-all-frontend:
    podSelector:
      matchLabels:
        app.kubernetes.io/name: frontend
    policyTypes:
      - Ingress
      - Egress
    ingress: []
    egress: []

  allow-gateway-ingress:
    podSelector:
      matchLabels:
        app.kubernetes.io/name: frontend
    policyTypes:
      - Ingress
    ingress:
      - from:
          - namespaceSelector:
              matchLabels:
                gateway: "true"
        ports:
          - protocol: TCP
            port: 8080

  allow-backend-egress:
    podSelector:
      matchLabels:
        app.kubernetes.io/name: frontend
    policyTypes:
      - Egress
    egress:
      - to:
          - podSelector:
              matchLabels:
                app.kubernetes.io/name: backend
        ports:
          - protocol: TCP
            port: 80
      - to:
          - namespaceSelector: {}
        ports:
          - protocol: UDP
            port: 53
```

### Platform limits

- NetworkPolicy is namespaced only — no cluster-scoped NetworkPolicy in this
  chart (use CiliumNetworkPolicy for cluster-wide needs).
- A `defaultDeny` shorthand with empty `ingress: []` / `egress: []` blocks all
  traffic of that type; the chart renders empty lists explicitly.
- `namespaceSelector: {}` selects all namespaces (e.g. for DNS egress to
  `port: 53`).
- `fromApp`/`toApp` shorthand (seen in [`examples/network-policy/`](../examples/network-policy/))
  resolves peers to `app.kubernetes.io/name` label selectors.
- The chart renders NetworkPolicy objects only; it does not install a CNI
  plugin. NetworkPolicy is enforced only when the cluster's CNI supports it
  (e.g. Cilium, Calico, Azure CNI, AWS VPC CNI). Plain kubenet does not
  enforce NetworkPolicy.

## Render verification

```console
helm lint . -f examples/networking-recipes/values.yaml
helm template demo . -f examples/networking-recipes/values.yaml --namespace demo-ns
```

The example renders 9 Services, 4 HTTPRoutes, 1 GRPCRoute, 1 TCPRoute, 1
UDPRoute, 1 TLSRoute, 4 NetworkPolicies, and 3 Deployments — all asserted by
[`examples/networking-recipes/checks.yaml`](../examples/networking-recipes/checks.yaml).
