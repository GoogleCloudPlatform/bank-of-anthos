# Releasing Bank of Anthos

This document describes how maintainers build, test, tag, and publish a new release of Bank of Anthos.

## Prerequisites for cutting a release

### General prerequisites (required for all releases)

1. **Confirm `main` is green**: Verify the latest commit on `main` has passing CI checks. Core UI user journeys (account creation, login and invalid-credential handling, deposits, transfers, redirects, and invalid input handling) are covered automatically by Cypress E2E tests in PR CI.

2. **Verify non-automated user journeys** (when relevant code or manifests changed):

   - Deploy Bank of Anthos on a new GCP project/GKE cluster following the [README](/README.md) instructions.
   - Deploy Bank of Anthos on a GKE cluster with Cloud Service Mesh enabled by applying `extras/istio/` on top of `kubernetes-manifests/`.
   - Confirm Java app-level metrics appear in the Cloud Monitoring dashboard in `extras/metrics-dashboard/`.
   - Confirm traces appear in Cloud Trace.
   - Confirm toggling `ENABLE_METRICS=false` and `ENABLE_TRACING=false` disables metrics and trace export.

3. **Choose the next release tag**: Choose the logical [next release tag](https://github.com/GoogleCloudPlatform/bank-of-anthos/releases) using [semantic versioning](https://semver.org/): `vX.Y.Z`.

   If the release includes significant feature changes, increment the minor version (`Y`). Otherwise, for bug-fix or routine releases, increment the patch version (`Z`).

### GitHub Actions prerequisites (Option A)

The **Manual Release Builder** workflow (`.github/workflows/make-release.yaml`) uses the following repository secrets:

- **Google Cloud authentication** (required): Either `GCP_CREDENTIALS_JSON` (Service Account key JSON) or Workload Identity Federation (`GCP_WORKLOAD_IDENTITY_PROVIDER` and `GCP_SERVICE_ACCOUNT`) with push access to `us-central1-docker.pkg.dev/bank-of-anthos-ci/bank-of-anthos`.
- **`RELEASE_PAT`** (optional): A token for a CLA-covered maintainer or bot account with `contents: write` and `pull-requests: write`.
  - When `RELEASE_PAT` is set, the workflow pushes `release/vX.Y.Z` and opens the release PR automatically.
  - When `RELEASE_PAT` is **not** set, the workflow pushes `release/vX.Y.Z` (with the commit attributed to the triggering maintainer) and prints a pre-filled 1-click link and `gh pr create` command in the workflow summary so you can open the PR under your own GitHub account. Opening a PR via `GITHUB_TOKEN` makes `github-actions[bot]` the PR opener, which fails `cla/google` and gates Cloud Build (`/gcbrun`) and `pull_request` Actions workflows.

### Local run prerequisites (Option B)

If you run the release script locally instead of using GitHub Actions, ensure you also satisfy the following:

1. Start from a clean, up-to-date `main` branch:

   ```sh
   git checkout main
   git pull --ff-only origin main
   ```

2. Ensure the following tools are installed and in your `PATH`:
   - `realpath` (from `coreutils`)
   - `skaffold` (v2.26.0+)
   - `kustomize` (or `kubectl`, used by `skaffold render`)
   - `gcloud`
   - `docker`
   - `python3`
   - JDK 21 (required for Maven/Jib builds of the Java ledger services)

3. Authenticate `gcloud` and Docker to Artifact Registry:

   ```sh
   gcloud auth login
   gcloud auth configure-docker us-central1-docker.pkg.dev
   ```

## Build the release branch

You can build and push the release branch either via GitHub Actions (recommended) or from your local machine.

### Option A: Trigger via GitHub Actions (recommended)

A manually triggered GitHub Actions workflow builds and pushes the release images, renders the manifests, and pushes the `release/vX.Y.Z` branch (the `vX.Y.Z` tag is created automatically on `main` after the PR merges).

1. Go to the repository on GitHub and open the **Actions** tab.
2. Select the **Manual Release Builder** workflow.
3. Click **Run workflow**, enter the new version (for example, `v0.6.12`), and start the run.
4. Once the run completes:
   - If `RELEASE_PAT` is configured, a release PR targeting `main` is opened automatically.
   - Otherwise, open the workflow run summary and click the pre-filled **Create release PR** link (or run the printed `gh pr create` command).

### Option B: Run locally

Run `make-release.sh` from the repository root:

```sh
export NEW_VERSION=vX.Y.Z
export REPO_PREFIX=us-central1-docker.pkg.dev/bank-of-anthos-ci/bank-of-anthos
./docs/releasing/make-release.sh
```

This script performs the following steps:

1. Clears out the previous release manifests in `kubernetes-manifests/`.
2. Builds, tags, and pushes all release images to Artifact Registry using `skaffold build`.
3. Renders each service's standalone `k8s/overlays/development` manifest into `kubernetes-manifests/` using `skaffold render` (without duplicating database dependencies or shared ACM overlays/secrets).
4. Assembles `kubernetes-manifests/config.yaml` from the shared ConfigMaps and public `ServiceAccount` (`bank-of-anthos`).
5. Updates `VERSION` environment variables in `kubernetes-manifests/`, `sync_branch` in `iac/tf-anthos-gke/terraform.tfvars`, and DB image digests in `extras/backup/kubernetes-manifests/`.
6. Validates the rendered manifests (checking image tags, license headers, `ServiceAccount`, and ensuring no `Secret/jwt-key` or duplicated DB manifests leaked in).
7. Creates and pushes the `release/vX.Y.Z` branch upstream.

### Troubleshooting script failures

If the script fails partway through, reset your local repository state before re-running:

```sh
git checkout main
git checkout -- kubernetes-manifests iac/tf-anthos-gke/terraform.tfvars extras/backup/kubernetes-manifests
git branch -D release/$NEW_VERSION
```

## Open and merge the release PR

If you ran Option B locally (or Option A without `RELEASE_PAT`), open a pull request from `release/vX.Y.Z` targeting `main` (using the link from the workflow summary, the [branches page](https://github.com/GoogleCloudPlatform/bank-of-anthos/branches), or `gh pr create`).

Opening the PR as a CLA-covered maintainer triggers all required checks automatically (`cla/google`, `header-check`, `tf-validate-ci`, `CodeQL`, and `pull-request-ci (bank-of-anthos-ci)`). Once the PR is approved and all checks pass, merge it into `main`.

## Publish release notes

Once the PR is merged, the `Tag Release on Merge` workflow (`.github/workflows/tag-release.yaml`) automatically creates and pushes the annotated `vX.Y.Z` tag on the merged commit on `main`.

1. Open the [tags page](https://github.com/GoogleCloudPlatform/bank-of-anthos/tags) and confirm `vX.Y.Z` exists (or create the tag targeting `main` from the GitHub Releases UI if the workflow has not finished).
2. Click the menu on the `vX.Y.Z` tag row and select **Create release**.
3. Write a concise summary of changes since the previous release (bug fixes, new features, notable dependency updates). See past [releases](https://github.com/GoogleCloudPlatform/bank-of-anthos/releases) for format examples.

> **Note:** No release assets need to be uploaded manually; GitHub attaches source archives from the tagged revision automatically.

## Deploy to the production environment

After the release PR is merged and release notes are published, deploy the release-tagged (`vX.Y.Z`) images to the live production instance (`https://cymbal-bank.fsi.cymbal.dev`).

> **Important:** Create Cloud Deploy releases pinned to the `:vX.Y.Z` tags rather than promoting `:latest` `main`-branch staging releases. Artifact Registry's `delete-untagged-images` cleanup policy deletes untagged `:latest` digests after 14 days (causing `ImagePullBackOff` on node rotations), whereas `vX.Y.Z`-tagged release images are exempt from cleanup.

1. Create a Cloud Deploy release for each of the 6 services pinned to `vX.Y.Z` (from a clean checkout of tag `vX.Y.Z`, using each pipeline's dedicated `release-source-staging-*` bucket):

   ```sh
   export VERSION=vX.Y.Z
   export RELEASE_SUFFIX=$(echo "${VERSION}" | tr '.' '-')
   export REPO="us-central1-docker.pkg.dev/bank-of-anthos-ci/bank-of-anthos"

   create_release() {
     local svc="$1"
     local skaffold_file="$2"
     gcloud deploy releases create "${svc}-${RELEASE_SUFFIX}" \
       --project=bank-of-anthos-ci \
       --region=us-central1 \
       --delivery-pipeline="${svc}" \
       --source=. \
       --skaffold-file="${skaffold_file}" \
       --gcs-source-staging-dir="gs://release-source-staging-${svc}-682719828243/${VERSION}" \
       --images="${svc}=${REPO}/${svc}:${VERSION},e2e-tests=${REPO}/e2e-tests:${VERSION}"
   }

   create_release frontend           src/frontend/skaffold.yaml
   create_release userservice        src/accounts/userservice/skaffold.yaml
   create_release contacts           src/accounts/contacts/skaffold.yaml
   create_release ledgerwriter       src/ledger/ledgerwriter/skaffold.yaml
   create_release balancereader      src/ledger/balancereader/skaffold.yaml
   create_release transactionhistory src/ledger/transactionhistory/skaffold.yaml
   ```

2. Open the [Cloud Deploy dashboard](https://pantheon.corp.google.com/deploy/delivery-pipelines?project=bank-of-anthos-ci), verify that each `${svc}-${RELEASE_SUFFIX}` staging rollout is green, and click **Promote** (or promote via CLI with `gcloud deploy releases promote --delivery-pipeline="${svc}" --release="${svc}-${RELEASE_SUFFIX}" --project=bank-of-anthos-ci --region=us-central1`).

   ![Cloud Deploy](/docs/img/cloud-deploy.png)

3. Wait for all 6 production rollouts (including post-deploy verification) to succeed.
4. Verify the production deployment is healthy at https://cymbal-bank.fsi.cymbal.dev.

## Update the ledgermonolith bucket

Check whether `src/ledgermonolith/` changed since the previous release tag:

```sh
git log vPREVIOUS..HEAD --oneline -- src/ledgermonolith/
```

If there are commits affecting `src/ledgermonolith/`, rebuild and push the monolith artifacts to the GCS bucket:

```sh
export PROJECT_ID=bank-of-anthos-ci
export GCS_BUCKET=bank-of-anthos-ci
export ZONE=us-central1-c
make monolith-build
```

## Announce the new release internally

Once the release is published and production is updated, announce it via [g/bank-of-anthos-announce](https://groups.google.com/a/google.com/g/bank-of-anthos-announce).
