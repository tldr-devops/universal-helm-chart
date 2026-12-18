# StatefulSet per-pod claims

This mechanics example runs three BusyBox pods. Each periodically appends its
hostname to a file on its own `volumeClaimTemplates` claim, mounted at
`/var/lib/ledger`. The chart automatically creates the headless Service used by
the StatefulSet; no client Service ports or HTTP claims are configured.

A cluster StorageClass capable of provisioning the requested 2Gi
ReadWriteOnce claims is required (or configure a suitable default StorageClass).
Without a provisioner/default class, the pods will remain pending.

This is a mechanics example with independent files, not a replicated database
and not proof of persistence across runtime failures or cluster operations.
