terraform {
  required_version = ">=1.10.0"

  required_providers {
    incus = {
      source = "lxc/incus"
      # renovate: datasource=github-releases depName=lxc/terraform-provider-incus versioning=hashicorp
      version = "~>1.2.0"
    }

    random = {
      source = "hashicorp/random"
      # renovate-off: datasource=github-releases depName=hashicorp/terraform-provider-random versioning=hashicorp
      version = "~>3.9.0"
    }

    null = {
      source = "hashicorp/null"
      # renovate-off: datasource=github-releases depName=hashicorp/terraform-provider-null versioning=hashicorp
      version = "~>3.3.0"
    }

    lldap = {
      source = "tasansga/lldap"
      # renovate: datasource=github-releases depName=tasansga/terraform-provider-lldap extractVersion=^v(?<version>.+)$ versioning=hashicorp
      version = "~> 0.5.0"
    }

    openwrt = {
      source = "foxboron/openwrt"
      # renovate: datasource=github-releases depName=foxboron/terraform-provider-openwrt versioning=hashicorp
      version = "~>0.3.0"
    }

    desec = {
      source = "timofurrer/desec"
      # renovate: datasource=github-releases depName=timofurrer/terraform-provider-desec versioning=hashicorp
      version = "~>0.6.4"
    }

    netbird = {
      source = "netbirdio/netbird"
      # renovate: datasource=github-releases depName=netbirdio/terraform-provider-netbird versioning=hashicorp
      version = "~>0.0.11"
    }
  }
}


