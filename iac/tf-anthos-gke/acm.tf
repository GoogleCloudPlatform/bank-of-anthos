/**
 * Copyright 2022 Google LLC
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

resource "google_gke_hub_feature" "acm" {
  provider = google-beta
  name     = "configmanagement"
  location = "global"
  project  = data.google_project.project.project_id

  depends_on = [module.enabled_google_apis]
}

resource "google_gke_hub_feature_membership" "acm" {
  provider   = google-beta
  project    = data.google_project.project.project_id
  location   = "global"
  feature    = google_gke_hub_feature.acm.name
  membership = google_gke_hub_membership.gke.membership_id

  configmanagement {
    config_sync {
      enabled       = true
      source_format = "unstructured"
      git {
        sync_repo   = var.sync_repo
        sync_branch = var.sync_branch
        sync_rev    = var.sync_rev
        policy_dir  = var.policy_dir
        secret_type = "none"
      }
    }
  }

  depends_on = [time_sleep.wait-for-istio-labels]
}
