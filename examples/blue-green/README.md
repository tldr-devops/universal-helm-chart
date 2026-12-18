# Blue/green HTTPRoute promotion

This example renders two distinct Deployments and Services and one HTTPRoute
attached to the pre-existing `public-gateway` Gateway in `gateway-system`.
The route's service backends resolve to `demo-blue` and `demo-blue-green`; the
latter is explicitly defined under `apps.blue.services` and selects the green
Deployment's stable labels. The generated default Service selects blue.

## Render cases

- Base: `helm template demo . -f examples/blue-green/values-base.yaml` renders
  blue at weight 100 and green at weight 0.
- Green promotion: add `-f examples/blue-green/values-green.yaml` to the base
  command. It renders weights 0 and 100 respectively. Values lists replace on
  merge, so the overlay intentionally supplies the complete `backendRefs` list
  and matching rule rather than a partial list update.

The chart test harness runs both cases as separate fixtures and asserts the
resolved backend Service names, weights, and selectors against both Deployment
workloads. Checks use the harness's stable default release name, `demo`.

## Requirements and limits

Rendering requires no cluster. To use the result, the cluster must be able to
pull both example images and have a compatible Gateway API installation, with
the `public-gateway` Gateway and its `https` listener already present and
configured to accept the route. No route controller, real traffic, backend
health, readiness, or promotion/rollback behavior is exercised or guaranteed
by these render assertions.
