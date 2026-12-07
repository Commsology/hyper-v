terraform {
  required_version = ">= 1.5"

  required_providers {
    ibm = {
      source  = "IBM-Cloud/ibm"
      version = ">= 1.70.0"
    }
  }
}

# The API key comes from the environment (IBMCLOUD_API_KEY or IC_API_KEY),
# or from Schematics, which injects it into the workspace.
provider "ibm" {
  region = var.region
}
