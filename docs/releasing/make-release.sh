#!/bin/bash
# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euxo pipefail

# set env
REPO_PREFIX="${REPO_PREFIX:-us-central1-docker.pkg.dev/bank-of-anthos-ci/bank-of-anthos}"
PROFILE="development"
RELEASE_DIR="kubernetes-manifests"

# move to repo root
SCRIPT_DIR=$(dirname "$(realpath "$0")")
REPO_ROOT=$(realpath "${SCRIPT_DIR}/../..")
cd "${REPO_ROOT}"

# validate version variable
NEW_VERSION="${NEW_VERSION:-}"
if [[ -z "${NEW_VERSION}" ]]; then
    echo "error: NEW_VERSION environment variable must be set."
    echo "usage: export NEW_VERSION=v1.0.0 && ./docs/releasing/make-release.sh"
    exit 1
fi

# validate version number format (format: v0.0.0)
if [[ ! "${NEW_VERSION}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "${NEW_VERSION} argument must conform to regex string: ^v[0-9]+\.[0-9]+\.[0-9]+$"
    echo "ex. v1.0.1"
    exit 1
fi

# ensure there are no uncommitted changes
if [[ $(git status -s | wc -l) -gt 0 ]]; then
    echo "error: can't have uncommitted changes. Current status:"
    git status
    exit 1
fi

# ensure required CLI tools are in PATH
for cmd in gcloud skaffold python3; do
    if ! command -v "${cmd}" &> /dev/null; then
        echo "error: ${cmd} could not be found in PATH"
        exit 1
    fi
done

# fail fast: check if branch or tag already exists
if git rev-parse "refs/tags/${NEW_VERSION}" &>/dev/null; then
    echo "error: tag ${NEW_VERSION} already exists"
    exit 1
fi
if git show-ref --verify --quiet "refs/heads/release/${NEW_VERSION}" || \
   git show-ref --verify --quiet "refs/remotes/origin/release/${NEW_VERSION}"; then
    echo "error: release branch release/${NEW_VERSION} already exists"
    exit 1
fi

# setup cleanup trap for local Skaffold config and temporary files
TMP_DIR=$(mktemp -d "${REPO_ROOT}/.release-tmp.XXXXXX")
RENDER_CONFIG="${REPO_ROOT}/.skaffold-release-render.yaml"
function cleanup {
  echo "Performing cleanup..."
  skaffold config unset local-cluster || true
  rm -f "${REPO_ROOT}/artifacts.json" "${RENDER_CONFIG}"
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

# clear out previous release content
rm -rf "${REPO_ROOT}/${RELEASE_DIR}"
mkdir "${REPO_ROOT}/${RELEASE_DIR}"

# build and push release images
skaffold config set local-cluster false
skaffold build --file-output="${REPO_ROOT}/artifacts.json" --profile "${PROFILE}" \
               --default-repo="${REPO_PREFIX}" --tag="${NEW_VERSION}"
skaffold config unset local-cluster

# render each service's standalone kustomize overlay (without Skaffold requires
# or the shared ACM development overlay, avoiding duplicate DBs/ConfigMaps/jwt-key)
render_service() {
  local output_name="$1"
  local overlay_path="$2"
  local rendered_file="${TMP_DIR}/${output_name}.yaml"

  cat > "${RENDER_CONFIG}" <<EOF
apiVersion: skaffold/v4beta1
kind: Config
metadata:
  name: release-render
manifests:
  kustomize:
    paths:
      - ${overlay_path}
EOF

  skaffold render \
    --filename="${RENDER_CONFIG}" \
    --build-artifacts="${REPO_ROOT}/artifacts.json" \
    --digest-source=none \
    --offline=true \
    --output="${rendered_file}"

  {
    cat "${SCRIPT_DIR}/header.txt"
    echo ""
    cat "${rendered_file}"
  } > "${REPO_ROOT}/${RELEASE_DIR}/${output_name}.yaml"
}

render_service "frontend"            "src/frontend/k8s/overlays/development"
render_service "contacts"            "src/accounts/contacts/k8s/overlays/development"
render_service "userservice"         "src/accounts/userservice/k8s/overlays/development"
render_service "balance-reader"      "src/ledger/balancereader/k8s/overlays/development"
render_service "ledger-writer"       "src/ledger/ledgerwriter/k8s/overlays/development"
render_service "transaction-history" "src/ledger/transactionhistory/k8s/overlays/development"
render_service "loadgenerator"       "src/loadgenerator/k8s/overlays/development"
render_service "ledger-db"           "src/ledger/ledger-db/k8s/overlays/development"
render_service "accounts-db"         "src/accounts/accounts-db/k8s/overlays/development"

# assemble shared config.yaml (ConfigMaps + public ServiceAccount without internal WIF annotation)
{
  cat "${SCRIPT_DIR}/header.txt"
  echo ""
  awk '/^apiVersion:/{found=1} found' "${REPO_ROOT}/iac/acm-multienv-cicd-anthos-autopilot/base/config.yaml"
  echo "---"
  awk '/^apiVersion:/{found=1} found' "${REPO_ROOT}/iac/acm-multienv-cicd-anthos-autopilot/base/sa.yaml"
} > "${REPO_ROOT}/${RELEASE_DIR}/config.yaml"

# update version in manifests, terraform vars, and extras/backup DB manifests,
# then validate rendered output before committing
NEW_VERSION="${NEW_VERSION}" \
RELEASE_DIR="${REPO_ROOT}/${RELEASE_DIR}" \
ARTIFACTS_FILE="${REPO_ROOT}/artifacts.json" \
REPO_ROOT="${REPO_ROOT}" \
python3 - <<'PY'
import json
import os
import pathlib
import re
import sys

new_version = os.environ["NEW_VERSION"]
release_dir = pathlib.Path(os.environ["RELEASE_DIR"])
artifacts_file = pathlib.Path(os.environ["ARTIFACTS_FILE"])
repo_root = pathlib.Path(os.environ["REPO_ROOT"])

# 1. Replace VERSION value: dev -> value: vX.Y.Z in rendered manifests
for path in sorted(release_dir.glob("*.yaml")):
    text = path.read_text(encoding="utf-8")
    updated = text.replace("value: dev", f"value: {new_version}")
    if updated != text:
        path.write_text(updated, encoding="utf-8")

# 2. Update sync_branch in iac/tf-anthos-gke/terraform.tfvars
tfvars_path = repo_root / "iac/tf-anthos-gke/terraform.tfvars"
tfvars_text = tfvars_path.read_text(encoding="utf-8")
tfvars_updated, count = re.subn(
    r'^(sync_branch\s*=\s*).*$',
    rf'\1"release/{new_version}"',
    tfvars_text,
    flags=re.MULTILINE,
)
if count != 1:
    sys.exit(f"error: expected 1 sync_branch line in {tfvars_path}, matched {count}")
tfvars_path.write_text(tfvars_updated, encoding="utf-8")

# 3. Update DB image tags in extras/backup/kubernetes-manifests/
artifacts = json.loads(artifacts_file.read_text(encoding="utf-8"))
tags_by_image = {b["imageName"]: b["tag"] for b in artifacts.get("builds", [])}

for db_name in ("accounts-db", "ledger-db"):
    tag = tags_by_image.get(db_name)
    if not tag:
        sys.exit(f"error: missing {db_name} build entry in {artifacts_file}")
    backup_path = repo_root / f"extras/backup/kubernetes-manifests/{db_name}.yaml"
    backup_text = backup_path.read_text(encoding="utf-8")
    backup_updated, n = re.subn(
        rf'^(\s*image:\s*).*?/{re.escape(db_name)}:.*$',
        rf'\1{tag}',
        backup_text,
        flags=re.MULTILINE,
    )
    if n != 1:
        sys.exit(f"error: expected 1 {db_name} image line in {backup_path}, matched {n}")
    backup_path.write_text(backup_updated, encoding="utf-8")

# 4. Sanity-check rendered manifests
service_files = [
    "frontend.yaml",
    "contacts.yaml",
    "userservice.yaml",
    "balance-reader.yaml",
    "ledger-writer.yaml",
    "transaction-history.yaml",
    "loadgenerator.yaml",
    "ledger-db.yaml",
    "accounts-db.yaml",
]
errors = []

for name in service_files:
    p = release_dir / name
    text = p.read_text(encoding="utf-8")
    if f":{new_version}@sha256:" not in text:
        errors.append(f"{name}: missing :{new_version}@sha256: image reference")
    if "value: dev" in text:
        errors.append(f"{name}: still contains 'value: dev'")
    if "kind: Secret" in text or "name: jwt-key" in text:
        errors.append(f"{name}: unexpectedly contains Secret/jwt-key")
    if "gke-workload-development@bank-of-anthos-ci" in text:
        errors.append(f"{name}: unexpectedly contains internal development GSA annotation")
    if name != "accounts-db.yaml" and "name: accounts-db\n" in text and "kind: StatefulSet" in text:
        errors.append(f"{name}: unexpectedly duplicates accounts-db StatefulSet")
    if name != "ledger-db.yaml" and "name: ledger-db\n" in text and "kind: StatefulSet" in text:
        errors.append(f"{name}: unexpectedly duplicates ledger-db StatefulSet")

config_text = (release_dir / "config.yaml").read_text(encoding="utf-8")
if "kind: ServiceAccount" not in config_text or "name: bank-of-anthos" not in config_text:
    errors.append("config.yaml: missing ServiceAccount/bank-of-anthos")
if "gke-workload-development@bank-of-anthos-ci" in config_text:
    errors.append("config.yaml: unexpectedly contains internal development GSA annotation")

if errors:
    sys.exit("error: release manifest validation failed:\n  - " + "\n  - ".join(errors))
PY

# create release branch (tag is created on main after the PR merges)
git checkout -b "release/${NEW_VERSION}"
git add "${REPO_ROOT}/${RELEASE_DIR}"/*.yaml
git add "${REPO_ROOT}/iac/tf-anthos-gke/terraform.tfvars"
git add "${REPO_ROOT}/extras/backup/kubernetes-manifests/accounts-db.yaml"
git add "${REPO_ROOT}/extras/backup/kubernetes-manifests/ledger-db.yaml"
git commit -m "release/${NEW_VERSION}"

# push branch upstream
git push --set-upstream origin "release/${NEW_VERSION}"
