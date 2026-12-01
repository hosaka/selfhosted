terraform {
  required_providers {
    incus = {
      source  = "lxc/incus"
      version = "~>1.2.0"
    }

    random = {
      source  = "hashicorp/random"
      version = "~>3.9.0"
    }
  }
}


