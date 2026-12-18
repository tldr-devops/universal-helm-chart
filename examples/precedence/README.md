# Precedence

This example shows the observable winning value at each overlay point for an app using single-container shorthand:

- `LOG_LEVEL`: global `info` → app `warn`; the rendered container has `warn`.
- CPU request: global `50m` → app `100m`; the rendered container requests `100m`.
- Replicas: app `2` → `overrides.workload.replicas` `3` → root JSON Merge Patch `4`; the rendered Deployment has `4` replicas.

With explicit `containers`, app-level container shorthand (`env`, `resources`, `image`, `ports`, etc.) is intentionally rejected. The separate [multi-container example](../multi-container/) proves global `LOG_LEVEL=info` → explicit container `LOG_LEVEL=debug`; app-level container defaults cannot be combined with that explicit map. These checks assert only final rendered values, including the image and Service identity/selector. They do not prove intermediate states or runtime behavior; this is render evidence only.

Lists replace rather than merge. For same-app overlay behavior involving lists, see the [same-app overlay example](../same-app-overlays/).
