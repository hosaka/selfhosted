locals {
  wakapi_ports = {
    api = 3000
  }
}

resource "incus_storage_volume" "wakapi_data" {
  name = "wakapi-data"
  pool = "linstor"

  config = merge({
    "initial.uid" = "65532"
    "initial.gid" = "65532"
  }, var.snapshots)
}

# todo: fails to start if authelia is not reachable

resource "incus_instance" "wakapi" {
  name = "wakapi"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:muety/wakapi:${var.versions.wakapi}"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/app/data"
      pool   = incus_storage_volume.wakapi_data.pool
      source = incus_storage_volume.wakapi_data.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.wakapi.nic
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.WAKAPI_PUBLIC_URL"                     = "https://waka.${var.public_domain}"
    "environment.WAKAPI_DB_NAME"                        = "/app/data/wakapi.db"
    "environment.WAKAPI_PASSWORD_SALT"                  = "${sensitive(var.secrets.password_salt)}"
    "environment.WAKAPI_INSECURE_COOKIES"               = "false"
    "environment.WAKAPI_ALLOW_SIGNUP"                   = "false"
    "environment.WAKAPI_DISABLE_FRONTPAGE"              = "true"
    "environment.WAKAPI_OIDC_ALLOW_SIGNUP"              = "true"
    "environment.WAKAPI_OIDC_PROVIDERS_0_NAME"          = "authelia"
    "environment.WAKAPI_OIDC_PROVIDERS_0_DISPLAY_NAME"  = "Authelia"
    "environment.WAKAPI_OIDC_PROVIDERS_0_CLIENT_ID"     = "${var.secrets.oidc_client_id}"
    "environment.WAKAPI_OIDC_PROVIDERS_0_CLIENT_SECRET" = "${sensitive(var.secrets.oidc_client_secret)}"
    "environment.WAKAPI_OIDC_PROVIDERS_0_ENDPOINT"      = "https://auth.${var.public_domain}"
    "environment.WAKAPI_LOG_FORMAT"                     = "json"
    "environment.TZ"                                    = var.timezone
  }
}

resource "null_resource" "wakapi_restart" {
  triggers = {
    config = nonsensitive(sha1(jsonencode(incus_instance.wakapi.config)))
  }

  provisioner "local-exec" {
    command = "incus restart ${incus_instance.wakapi.name}"
  }
}

output "probes" {
  value = [
    "https://waka.${var.public_domain}/api/health",
  ]
}

output "backups" {
  value = {
    wakapi = {
      volumes = {
        (incus_storage_volume.wakapi_data.name) = {}
      }
    }
  }
}

output "ingress" {
  value = {
    name   = "waka"
    public = ["waka.${var.public_domain}"]
    caddy  = <<-EOT
			waka.${var.public_domain} {
				reverse_proxy ${var.addresses.wakapi.ipv4}:${local.wakapi_ports.api}
			}
    EOT
  }
}

output "auth" {
  value = {
    groups = ["wakapi_user"]

    clients = {
      wakapi = {
        client_id                  = var.secrets.oidc_client_id
        client_secret              = sensitive(var.secrets.oidc_client_secret_hash)
        claims_policy              = "wakapi"
        authorization_policy       = "wakapi"
        require_pkce               = false
        redirect_uris              = ["https://waka.${var.public_domain}/oidc/authelia/callback"]
        scopes                     = ["openid", "email", "profile"]
        token_endpoint_auth_method = "client_secret_post"
      }
    }

    claims_policies = {
      wakapi = { id_token = ["email", "preferred_username"] }
    }

    authorization_policies = {
      wakapi = {
        default_policy = "deny"
        rules = [{
          policy  = "two_factor"
          subject = ["group:wakapi_user"]
        }]
      }
    }
  }
}
