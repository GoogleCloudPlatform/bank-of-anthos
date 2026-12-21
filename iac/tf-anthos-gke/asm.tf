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

resource "google_gke_hub_membership" "gke" {
  provider      = google-beta
  project       = data.google_project.project.project_id
  membership_id = "${module.gke.name}-membership"

  endpoint {
    gke_cluster {
      resource_link = "//container.googleapis.com/${module.gke.cluster_id}"
    }
  }

  authority {
    issuer = "https://container.googleapis.com/v1/${module.gke.cluster_id}"
  }

  depends_on = [module.enabled_google_apis]
}

resource "google_gke_hub_feature" "asm" {
  provider = google-beta
  name     = "servicemesh"
  location = "global"
  project  = data.google_project.project.project_id

  depends_on = [module.enabled_google_apis]
}

resource "google_gke_hub_feature_membership" "asm" {
  provider   = google-beta
  project    = data.google_project.project.project_id
  location   = "global"
  feature    = google_gke_hub_feature.asm.name
  membership = google_gke_hub_membership.gke.membership_id

  mesh {
    management = "MANAGEMENT_AUTOMATIC"
  }
}

module "istio-annotation" {
  source = "terraform-google-modules/gcloud/google//modules/kubectl-wrapper"

  project_id              = data.google_project.project.project_id
  cluster_name            = module.gke.name
  cluster_location        = module.gke.location
  module_depends_on       = [google_gke_hub_feature_membership.asm]
  kubectl_create_command  = "kubectl annotate --overwrite namespace default mesh.cloud.google.com/proxy='{\"managed\":\"true\"}'"
  kubectl_destroy_command = "kubectl annotate --overwrite namespace default mesh.cloud.google.com/proxy='{\"managed\":\"false\"}'"
}


module "istio-injection-label" {
  source = "terraform-google-modules/gcloud/google//modules/kubectl-wrapper"

  project_id              = data.google_project.project.project_id
  cluster_name            = module.gke.name
  cluster_location        = module.gke.location
  module_depends_on       = [google_gke_hub_feature_membership.asm]
  kubectl_create_command  = "kubectl label namespace default istio-injection=enabled istio.io/rev- --overwrite"
  kubectl_destroy_command = "kubectl label namespace default istio-injection-"
}
    
resource "time_sleep" "wait-for-istio-labels" {
  depends_on        = [module.istio-annotation, module.istio-injection-label]

  create_duration   = "30s"
}
