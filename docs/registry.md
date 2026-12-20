# Install from GitHub Container Registry

The release OCI reference is:

```text
oci://ghcr.io/tldr-devops/charts/universal-app
```

Confirm that the package is visible to you before installing; this document
does not verify current GHCR package visibility. To check read access, run
`helm show chart <OCI ref> --version 1.1.0` or `helm pull <OCI ref> --version 1.1.0`.

Use an exact chart version; the current chart version in this repository is
`1.1.0`. Use these commands after that version has been published:

```console
helm show chart oci://ghcr.io/tldr-devops/charts/universal-app --version 1.1.0
helm install my-release oci://ghcr.io/tldr-devops/charts/universal-app \
  --version 1.1.0 -f my-values.yaml --namespace apps --create-namespace
```

Replace `my-values.yaml` with your own values file. The chart archive does not
include this repository's `examples/` directory.

## Public and private package access

GitHub Packages permits anonymous pulls of public container packages. If this
package is public, Helm pulls do not require login. If it is private, local CLI
pulls require a GitHub Personal Access Token (classic) with `read:packages` and
access to the package. Do not assume visibility: it can be changed in the
package's GitHub settings.

For a private package, enter the token without putting it in shell history or
the command line. In Bash:

```bash
read -rsp 'GitHub token: ' GHCR_TOKEN
printf '\n'
printf '%s' "$GHCR_TOKEN" | helm registry login ghcr.io \
  --username YOUR_GITHUB_USERNAME --password-stdin
unset GHCR_TOKEN
```

Do not put a token in chart values, a registry URL, a command argument, or a
committed file. Avoid recording it in shell history or logs. Helm stores
registry credentials in its client-side registry configuration; protect that
configuration as a credential and do not expose its contents. To remove the
saved login when finished:

```console
helm registry logout ghcr.io
```

## GitHub Actions versus local CLI

In GitHub Actions, the workflow can authenticate with its `GITHUB_TOKEN` when
the repository has been granted access to the package and the workflow has the
required package permissions. That workflow-provided token is not a substitute
for a local CLI credential. Local private pulls use the PAT procedure above;
public pulls may be anonymous. Registry access was not tested as part of this
documentation change.

## Sources

- [Helm registry login](https://helm.sh/docs/helm/helm_registry_login/) — login
  syntax and `--password-stdin`.
- [Working with the Container registry](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry)
  — anonymous public pulls, private package permissions, and token requirements.
