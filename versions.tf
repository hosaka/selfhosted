terraform {
  required_version = ">=1.10.0"

  required_providers {
    incus = {
      source = "lxc/incus"
      # renovate: datasource=github-releases depName=lxc/terraform-provider-incus versioning=hashicorp
      version = "~>1.2.0"
    }

    random = {
      source  = "hashicorp/random"
      version = "~>3.9.0"
    }

    null = {
      source  = "hashicorp/null"
      version = "~>3.3.0"
    }

    lldap = {
      source  = "tasansga/lldap"
      version = "~>0.4.5"
    }

    openwrt = {
      source  = "foxboron/openwrt"
      version = "~>0.3.0"
    }

    desec = {
      source  = "timofurrer/desec"
      version = "~>0.6.4"
    }

    netbird = {
      source  = "netbirdio/netbird"
      version = "~>0.0.11"
    }
  }
}


