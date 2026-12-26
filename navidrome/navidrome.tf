locals {
  navidrome_ports = {
    webui = 4533
  }

  navidrome_url = "https://navidrome.${var.public_domain}"
  authelia_host = "auth.${var.public_domain}"

  oidc_config_path = "/etc/navidrome/oidc-login.json"
  oidc_config = sensitive(jsonencode({
    idps = [{
      id           = "authelia"
      label        = "Sign in with Authelia"
      issuer       = "https://${local.authelia_host}"
      clientId     = var.secrets.oidc_client_id
      clientSecret = var.secrets.oidc_client_secret
    }]
  }))

  oidc_setup = templatefile("${path.module}/oidc-setup.sh.tftpl", {
    webui_port     = local.navidrome_ports.webui
    plugin_version = var.versions.oidc_plugin
    plugin_sha256  = var.versions.oidc_plugin_sha256
    config_path    = local.oidc_config_path
    allowed_host   = local.authelia_host
  })
}

resource "incus_storage_volume" "navidrome_data" {
  name = "navidrome-data"
  pool = "linstor"

  config = var.snapshots
}

resource "incus_instance" "navidrome" {
  name = "navidrome"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:navidrome/navidrome:${var.versions.navidrome}"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/data"
      pool   = incus_storage_volume.navidrome_data.pool
      source = incus_storage_volume.navidrome_data.name
    }
  }

  device {
    name = "music"
    type = "disk"
    properties = {
      path     = "/music"
      pool     = var.media_pool
      source   = "${var.media_source}/collection/music"
      readonly = "true"
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.navidrome.nic
  }

  file {
    content            = local.oidc_config
    target_path        = local.oidc_config_path
    mode               = "0600"
    create_directories = true
  }

  file {
    content     = local.oidc_setup
    target_path = "/usr/local/bin/oidc-setup"
    mode        = "0755"
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.ND_SCANNER_SCHEDULE"        = "@daily"
    "environment.ND_ENABLETRANSCODINGCONFIG" = "false"
    "environment.ND_HIDEPASSWORDLOGIN"       = "true"
    # data collection: https://www.navidrome.org/docs/getting-started/insights/
    "environment.ND_ENABLEINSIGHTSCOLLECTOR" = "true"
  }
}

# plugins are set up in the database, and the server only reads it on start
resource "null_resource" "navidrome_oidc" {
  triggers = {
    config = nonsensitive(sha1(local.oidc_config))
    setup  = sha1(local.oidc_setup)
  }

  provisioner "local-exec" {
    command = "incus exec ${incus_instance.navidrome.name} -- oidc-setup && incus restart ${incus_instance.navidrome.name}"
  }
}

output "probes" {
  value = [
    "${local.navidrome_url}/ping",
  ]
}

output "backups" {
  value = {
    navidrome = {
      volumes = {
        (incus_storage_volume.navidrome_data.name) = {}
      }
    }
  }
}

output "ingress" {
  value = {
    name   = "navidrome"
    public = ["navidrome.${var.public_domain}"]
    caddy  = <<-EOT
			navidrome.${var.public_domain} {
				reverse_proxy ${var.addresses.navidrome.ipv4}:${local.navidrome_ports.webui}
			}
    EOT
  }
}

output "auth" {
  value = {
    groups = ["navidrome_user"]

    clients = {
      navidrome = {
        client_id                  = var.secrets.oidc_client_id
        client_secret              = sensitive(var.secrets.oidc_client_secret_hash)
        authorization_policy       = "navidrome"
        require_pkce               = true
        redirect_uris              = ["${local.navidrome_url}/auth/plugin/oidc-login/authelia/callback"]
        scopes                     = ["openid", "email", "profile"]
        token_endpoint_auth_method = "client_secret_basic"
      }
    }

    authorization_policies = {
      navidrome = {
        default_policy = "deny"
        rules = [{
          policy  = "one_factor"
          subject = ["group:navidrome_user"]
        }]
      }
    }
  }
}
