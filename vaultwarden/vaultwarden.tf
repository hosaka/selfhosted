locals {
  vaultwarden_ports = {
    webui = 80
  }
}

resource "incus_storage_volume" "vaultwarden_data" {
  name = "vaultwarden-data"
  pool = "linstor"

  config = var.snapshots
}

resource "incus_instance" "vaultwarden" {
  name = "vaultwarden"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:dani-garcia/vaultwarden:${var.versions.vaultwarden}-alpine"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/data"
      pool   = incus_storage_volume.vaultwarden_data.pool
      source = incus_storage_volume.vaultwarden_data.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.vaultwarden.nic
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.ADMIN_TOKEN"            = sensitive(var.secrets.admin_token)
    "environment.DOMAIN"                 = "https://vaultwarden.${var.public_domain}"
    "environment.INVITATIONS_ALLOWED"    = "false"
    "environment.ORG_CREATION_USERS"     = "none"
    "environment.PASSWORD_HINTS_ALLOWED" = "false"
    "environment.SHOW_PASSWORD_HINT"     = "false"
    "environment.SIGNUPS_ALLOWED"        = "false"
    "environment.SMTP_FROM"              = coalesce(var.smtp_from, "admin@${var.public_domain}")
    "environment.SMTP_HOST"              = var.secrets.smtp_host
    "environment.SMTP_PASSWORD"          = sensitive(var.secrets.smtp_password)
    "environment.SMTP_PORT"              = var.smtp_port
    "environment.SMTP_SECURITY"          = var.smtp_security
    "environment.SMTP_USERNAME"          = sensitive(var.secrets.smtp_username)
    "environment.SSO_ENABLED"            = "true"
    "environment.SSO_ONLY"               = "false"
    # on SSO signup associate a user with a matching email that already exists
    "environment.SSO_SIGNUPS_MATCH_EMAIL" = "true"
    "environment.SSO_AUTHORITY"           = "https://auth.${var.public_domain}"
    # openid scope is implicit and does not need to be included here
    "environment.SSO_SCOPES"        = "email profile offline_access vaultwarden"
    "environment.SSO_PKCE"          = "true"
    "environment.SSO_CLIENT_ID"     = var.secrets.oidc_client_id
    "environment.SSO_CLIENT_SECRET" = sensitive(var.secrets.oidc_client_secret)
    "environment.YUBICO_CLIENT_ID"  = var.secrets.yubico_client_id
    "environment.YUBICO_SECRET_KEY" = sensitive(var.secrets.yubico_secret_key)
    "environment.TZ"                = var.timezone
  }
}

output "probes" {
  value = [
    "https://vaultwarden.${var.public_domain}/alive",
  ]
}

output "backups" {
  value = {
    vaultwarden = {
      volumes = {
        (incus_storage_volume.vaultwarden_data.name) = {
          excludes = ["tmp"]
        }
      }
    }
  }
}

output "ingress" {
  value = {
    name   = "vaultwarden"
    public = ["vaultwarden.${var.public_domain}"]
    caddy  = <<-EOT
			vaultwarden.${var.public_domain} {
				encode zstd gzip

				header {
					# enable HTTP Strict Transport Security (HSTS)
					Strict-Transport-Security "max-age=31536000; preload"
					# remove server name
					-Server
				}

				# the admin interface stays on the LAN
				import local_only /admin*

				# proxy everything to Rocket
				reverse_proxy ${var.addresses.vaultwarden.ipv4}:${local.vaultwarden_ports.webui} {
					# send the true remote IP to Rocket, so fail2ban can ban collect IPs from the log
					header_up X-Real-IP {remote_host}
				}
			}
    EOT
  }
}

output "auth" {
  value = {
    groups = ["vaultwarden_admin", "vaultwarden_user"]

    clients = {
      vaultwarden = {
        client_id                  = var.secrets.oidc_client_id
        client_secret              = sensitive(var.secrets.oidc_client_secret_hash)
        claims_policy              = "vaultwarden"
        authorization_policy       = "vaultwarden"
        require_pkce               = true
        redirect_uris              = ["https://vaultwarden.${var.public_domain}/identity/connect/oidc-signin"]
        scopes                     = ["openid", "email", "profile", "offline_access", "vaultwarden"]
        grant_types                = ["authorization_code", "refresh_token"]
        token_endpoint_auth_method = "client_secret_basic"
      }
    }

    claims_policies = {
      vaultwarden = {
        id_token = ["vaultwarden_role"]
        custom_claims = {
          vaultwarden_role = {}
        }
      }
    }

    scopes = {
      vaultwarden = { claims = ["vaultwarden_role"] }
    }

    authorization_policies = {
      vaultwarden = {
        default_policy = "deny"
        rules = [{
          policy  = "one_factor"
          subject = ["group:vaultwarden_admin", "group:vaultwarden_user"]
        }]
      }
    }

    user_attributes = {
      vaultwarden_role = { expression = "\"vaultwarden_admin\" in groups ? [\"admin\"] : \"vaultwarden_user\" in groups ? [\"user\"] : [\"\"]" }
    }
  }
}
