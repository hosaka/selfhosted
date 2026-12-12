terraform {
  required_providers {
    incus = {
      source = "lxc/incus"
      # renovate: datasource=github-releases depName=lxc/terraform-provider-incus versioning=hashicorp
      version = "~>1.2.0"
    }

    null = {
      source  = "hashicorp/null"
      version = "~>3.3.0"
    }

    random = {
      source  = "hashicorp/random"
      version = "~>3.9.0"
    }
  }
}
