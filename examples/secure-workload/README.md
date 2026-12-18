# Secure workload

This example renders a Deployment with non-root execution, a read-only
container root filesystem, two writable `emptyDir` mounts, privilege escalation
disabled, all Linux capabilities dropped, and service-account token automount
disabled on both the generated ServiceAccount and Pod.

## Prerequisites and limits

- The example uses Docker Official Image `busybox:1.36`. Its official image
  documentation describes the BusyBox shell; it does not establish a default
  non-root UID or a guarantee about writable paths. The manifest explicitly
  requests UID 10001, so verify that the exact image/tag runs as that UID and
  that `/scratch` and `/tmp` are writable in your target runtime before use.
- Kubernetes must support the Pod and container security-context fields used
  here, and the cluster's policy/admission configuration must allow them.
- The writable paths are backed by `emptyDir`; they are ephemeral Pod storage,
  not persistent data storage. Ensure the workload has appropriate ephemeral
  storage limits and capacity for its use.
- `helm template` assertions verify rendered manifest fields only. They do not
  prove image behavior, cluster admission, or runtime enforcement.

Image documentation: <https://hub.docker.com/_/busybox> (Docker Official Image).
