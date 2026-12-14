terraform {
  required_version = ">=1.10.0"

  # the path comes from `just test vm`, so the state follows TEST_OUT
  backend "local" {}

  required_providers {
    incus = {
      source = "lxc/incus"
      # renovate: datasource=github-releases depName=lxc/terraform-provider-incus versioning=hashicorp
      version = "~>1.2.0"
    }

    local = {
      source = "hashicorp/local"
      # renovate-off: datasource=github-releases depName=hashicorp/terraform-provider-local versioning=hashicorp
      version = "~>2.6.0"
    }
  }
}

# only ever the workstation's own daemon, whatever the default remote of the client config is
provider "incus" {
  default_remote = "local"

  remote {
    name    = "local"
    address = "unix://"
  }
}
