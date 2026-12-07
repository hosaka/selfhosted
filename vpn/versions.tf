terraform {
  required_providers {
    netbird = {
      source  = "netbirdio/netbird"
      version = "~>0.0.11"
    }

    null = {
      source  = "hashicorp/null"
      version = "~>3.3.0"
    }
  }
}
