# DaemonSet example

This example has two render fixtures: `values-base.yaml` is a baseline Fluent Bit DaemonSet, and
`values-scheduling.yaml` is an optional scheduling overlay. The baseline uses Fluent Bit's dummy input
and sends its generated record to stdout. It does **not** read or collect host logs.

## Baseline security boundary

The baseline does not configure a `hostPath` volume, `hostNetwork`, `hostPID`, `hostIPC`, or privileged
mode. A DaemonSet schedules a pod per eligible node, but that alone does not grant access to node files
or host namespaces. The baseline is not a production log collector and its render checks do not establish
runtime behavior.

To build a real node log collector, configure the application with an input that reads the actual log file
paths used by the target nodes, and provide a **read-only `hostPath` mount** exposing those paths inside
the container. Configure the image and its input/configuration for the node layout and file paths; these
vary by platform and workload. This example intentionally provides no full values snippet for that
platform-specific setup. Use the chart's [values/interface reference](../../docs/ide.md) for fields such
as `image`, `mounts`, and `volumes`, and review the [production security patterns](../../docs/production.md)
before adapting a collector.

Admission policy such as Pod Security may restrict hostPath volumes, and cluster networking/CNI policy
may impose additional constraints. Check the target platform's rules before deployment. Host namespaces
or privileged mode require explicit platform security review and are usually unnecessary for basic
read-only file access; do not enable them by default.

## Scheduling overlay

The optional `values-scheduling.yaml` demonstrates a node selector, toleration, and preferred node
affinity. Its required selector `disktype=ssd` means the overlay can schedule only onto nodes carrying
that exact label; without a matching eligible node the pod may remain Pending. Apply the overlay only
when the label exists and that placement restriction is intended. These are scheduling examples, not
baseline prerequisites.

## Checks

The chart's render fixtures validate generated manifests and declared assertions; they do not test
admission, node scheduling, mounted host files, or log collection at runtime. Run `./tests/run-tests.sh`
for the repository-wide chart gate.
