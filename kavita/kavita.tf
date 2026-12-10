locals {
  kavita_ports = {
    webui = 5000
  }
}

resource "incus_storage_volume" "kavita_data" {
  name = "kavita-data"
  pool = "linstor"

  config = var.snapshots
}

resource "incus_instance" "kavita" {
  name = "kavita"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:kareadita/kavita:${var.versions.kavita}"

  device {
    name = "config"
    type = "disk"
    properties = {
      path   = "/kavita/config"
      pool   = incus_storage_volume.kavita_data.pool
      source = incus_storage_volume.kavita_data.name
    }
  }

  device {
    name = "books"
    type = "disk"
    properties = {
      path     = "/data/media"
      pool     = var.media_pool
      source   = "${var.media_source}/collection/books"
      readonly = "true"
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.kavita.nic
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.TZ" = var.timezone
  }
}

output "probes" {
  value = [
    "https://kavita.${var.public_domain}/api/health",
  ]
}

output "backups" {
  value = {
    kavita = {
      volumes = {
        (incus_storage_volume.kavita_data.name) = {
          excludes = ["backups"]
        }
      }
    }
  }
}

output "ingress" {
  value = {
    name  = "kavita"
    caddy = <<-EOT
			kavita.${var.public_domain} {
				encode gzip
				reverse_proxy ${var.addresses.kavita.ipv4}:${local.kavita_ports.webui}
			}
    EOT
  }
}

output "auth" {
  value = {
    groups = ["kavita_user"]

    clients = {
      kavita = {
        client_id                  = var.secrets.oidc_client_id
        client_secret              = sensitive(var.secrets.oidc_client_secret_hash)
        authorization_policy       = "kavita"
        require_pkce               = false
        redirect_uris              = ["https://kavita.${var.public_domain}/signin-oidc"]
        scopes                     = ["openid", "email", "profile", "groups", "offline_access"]
        token_endpoint_auth_method = "client_secret_post"
      }
    }

    authorization_policies = {
      kavita = {
        default_policy = "deny"
        rules = [{
          policy  = "two_factor"
          subject = ["group:kavita_user"]
        }]
      }
    }
  }
}
