terraform {
  required_providers {
    incus = {
      source = "lxc/incus"
      # renovate: datasource=github-releases depName=lxc/terraform-provider-incus versioning=hashicorp
      version = "~>1.2.0"
    }
  }
}


