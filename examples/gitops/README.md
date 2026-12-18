# GitOps with Argo CD

This page gives manifest examples for Argo CD and Flux to deploy this Helm chart
from OCI. These are external GitOps custom resources, not resources rendered by
the universal-app chart. The chart does not install either operator/controller
or their CRDs.

## Pin the chart version

Prerequisites: Argo CD and its Application CRD must already be installed, with
repository access configured. Store an `Application` manifest like this in the
Git repository Argo CD watches (for example, `application.yaml`). The chart's
`Chart.yaml` currently declares version `1.0.0`; use this exact
`targetRevision` only if that version has actually been published. The version
declaration alone does not prove registry availability.

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: demo-app
  namespace: argocd
spec:
  project: default
  source:
    repoURL: ghcr.io/tldr-devops/charts
    chart: universal-app
    targetRevision: 1.0.0
    helm:
      values: |
        apps:
          demo:
            image: nginx:1.27
  destination:
    server: https://kubernetes.default.svc
    namespace: demo
  syncPolicy:
    syncOptions:
      - CreateNamespace=true
```

For Argo CD's Helm-OCI source form, `repoURL` is the registry namespace without
`oci://`; `chart` names the artifact and `targetRevision` pins the chart version
exactly. Change the version only as an intentional Git change. Configure
registry credentials through Argo CD's supported repository-credential
mechanism when the OCI repository is private; never commit credentials in this
manifest.

The `Application` above is an Argo CD custom resource, which Argo CD reads from
Git and uses to manage the rendered workload in the destination namespace. The
chart renders the workload, not Argo CD's `Application` resource. Installing
this chart directly with Helm is a separate deployment path.

## ApplicationSet across registered clusters

The following List Generator sample creates one Application for each listed
cluster. Argo CD and its ApplicationSet controller/CRDs must already be
installed, and both clusters must already be registered with URLs matching
these entries. Replace the placeholder addresses with those registered URLs;
the sample does not register clusters or install/configure the controller.

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: demo-apps
  namespace: argocd
spec:
  goTemplate: true
  generators:
    - list:
        elements:
          - name: staging
            server: https://staging.example.invalid
            namespace: demo
          - name: production
            server: https://production.example.invalid
            namespace: demo
  template:
    metadata:
      name: 'demo-{{.name}}'
    spec:
      project: default
      source:
        repoURL: ghcr.io/tldr-devops/charts
        chart: universal-app
        targetRevision: 1.0.0
        helm:
          valuesObject:
            apps:
              demo:
                image: nginx:1.27
      destination:
        server: '{{.server}}'
        namespace: '{{.namespace}}'
```

## Flux HelmRelease from OCI

Flux's source-controller and helm-controller plus their CRDs must already be
installed. Apply these Flux resources through the Flux-managed Git source (or
another deliberate bootstrap mechanism); they are not rendered by the chart.
The OCI source and release are pinned to `1.0.0`:

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata:
  name: universal-app
  namespace: flux-system
spec:
  interval: 10m
  url: oci://ghcr.io/tldr-devops/charts/universal-app
  ref:
    semver: '1.0.0'
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: demo-app
  namespace: demo
spec:
  interval: 10m
  chart:
    spec:
      chart: universal-app
      version: '1.0.0'
      sourceRef:
        kind: OCIRepository
        name: universal-app
        namespace: flux-system
  values:
    apps:
      demo:
        image: nginx:1.27
```

Confirm the OCI artifact exists and check these resource versions/fields against
the installed Flux version before applying. For a private registry, use Flux's
supported credential mechanism; never put credentials in the manifests. The
examples are illustrative YAML and are not claims of CRD-schema or runtime
validation.

These are manifest examples only: they do not install controllers, verify
registry access, or prove that the illustrative image, namespaces, and cluster
destinations are appropriate. No live controller is required to review them.
