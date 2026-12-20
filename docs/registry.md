# GHCR access

The release OCI chart reference is `oci://ghcr.io/tldr-devops/charts/universal-app`. Confirm package visibility and the exact published version; this guide does not verify current GHCR access. Chart version in this checkout is `1.1.0`.

```console
helm show chart oci://ghcr.io/tldr-devops/charts/universal-app --version 1.1.0
helm install my-release oci://ghcr.io/tldr-devops/charts/universal-app \
  --version 1.1.0 -f my-values.yaml --namespace apps --create-namespace
```

The chart archive does not contain this repository's `examples/` directory. Supply your own values file when installing from OCI.

## Public and private packages

GitHub Packages permits anonymous pulls of public container packages. If this package is public, Helm pulls do not require login. If it is private, local CLI pulls require a GitHub Personal Access Token (classic) with `read:packages` and access to the package. Visibility can change in package settings.

For a private package, enter the token without putting it in shell history or the command line. In Bash:

```bash
read -rsp 'GitHub token: ' GHCR_TOKEN
printf '\n'
printf '%s' "$GHCR_TOKEN" | helm registry login ghcr.io \
  --username YOUR_GITHUB_USERNAME --password-stdin
unset GHCR_TOKEN
```

Do not put a token in chart values, a registry URL, a command argument, or a committed file. Avoid recording it in shell history or logs. Protect Helm's client-side registry configuration as a credential. Log out when finished:

```console
helm registry logout ghcr.io
```

In GitHub Actions, a workflow can authenticate with `GITHUB_TOKEN` when the repository has package access and the workflow has required package permissions. That token is not a substitute for local CLI credentials. Local private pulls use the PAT procedure above; public pulls may be anonymous. Registry access was not tested as part of this documentation change.

## Sources

- [Helm registry login](https://helm.sh/docs/helm/helm_registry_login/) — login syntax and `--password-stdin`.
- [GitHub Container registry](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry) — public pulls, package permissions, and token requirements.
