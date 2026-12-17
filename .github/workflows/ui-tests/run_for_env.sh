# Copyright 2022 Google LLC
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

set -x

# if cypress_baseurl is not set
if [[ -z "${CYPRESS_baseUrl}" ]]; then
    gcloud auth list
    # Get credentials for current Anthos cluster (staging/production)
    export ANTHOS_MEMBERSHIP_SHORT=$(echo $ANTHOS_MEMBERSHIP | cut -d/ -f6)
    export ARTIFACTS_BUCKET_NAME=gs://delivery-artifacts-$PIPELINE-$PROJECT
    gcloud container fleet memberships get-credentials $ANTHOS_MEMBERSHIP_SHORT
    if [[ "$ANTHOS_MEMBERSHIP_SHORT" == "staging-membership" ]]; then
        export CYPRESS_baseUrl=http://$(kubectl get service frontend --namespace bank-of-anthos-staging -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
    elif [[ "$ANTHOS_MEMBERSHIP_SHORT" == "production-membership" ]]; then
        export CYPRESS_baseUrl=https://$(kubectl get ingress frontend-ingress --namespace bank-of-anthos-production -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
    else
        echo ERROR: CYPRESS_baseUrl is not set and cannot be automatically determined. Exiting with status code 1.
        exit 1
    fi
fi

# run tests (optionally split into 2 non-conflicting parallel groups on multi-core CI runners)
EXIT_CODE=0
if [[ "${E2E_PARALLEL:-false}" == "true" ]]; then
    mkdir -p /tmp/cypress-worker-1 /tmp/cypress-worker-2
    XDG_CONFIG_HOME=/tmp/cypress-worker-1 CYPRESS_baseUrl=$CYPRESS_baseUrl NO_COLOR=1 \
        cypress run --reporter json-stream --browser chrome --headless \
        --spec "cypress/integration/deposit_spec.js,cypress/integration/transfer_spec.js" \
        > /tmp/cypress-worker-1.log 2>&1 &
    PID1=$!

    XDG_CONFIG_HOME=/tmp/cypress-worker-2 CYPRESS_baseUrl=$CYPRESS_baseUrl NO_COLOR=1 \
        cypress run --reporter json-stream --browser chrome --headless \
        --spec "cypress/integration/create_spec.js,cypress/integration/login_spec.js,cypress/integration/home_page_spec.js" \
        > /tmp/cypress-worker-2.log 2>&1 &
    PID2=$!

    RC1=0
    RC2=0
    wait $PID1 || RC1=$?
    wait $PID2 || RC2=$?

    echo "=== Cypress worker 1 (deposit, transfer) exit=${RC1} ==="
    cat /tmp/cypress-worker-1.log
    echo "=== Cypress worker 2 (create, login, home_page) exit=${RC2} ==="
    cat /tmp/cypress-worker-2.log

    if [[ $RC1 -ne 0 || $RC2 -ne 0 ]]; then
        EXIT_CODE=1
    fi
else
    CYPRESS_baseUrl=$CYPRESS_baseUrl NO_COLOR=1 cypress run --reporter json-stream --browser chrome --headless || EXIT_CODE=$?
fi

# if failed, copy screenshots to bucket and exit with status code 1
if [[ "$EXIT_CODE" -ne 0 ]]; then
    if [[ -n "${ARTIFACTS_BUCKET_NAME:-}" && -d /e2e/cypress/screenshots ]]; then
        export COPY_DESTINATION=$ARTIFACTS_BUCKET_NAME/$ROLLOUT/e2e/cypress/
        echo ERROR: Cypress E2E tests have failed. Screenshots will be uploaded to $COPY_DESTINATION
        gcloud storage cp -r /e2e/cypress/screenshots $COPY_DESTINATION || true
    fi
    exit 1
fi
