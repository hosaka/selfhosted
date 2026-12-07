locals {
  netbird_ports = {
    server    = 80
    dashboard = 80
    metrics   = 9090
  }

  netbird_url = "https://vpn.${var.public_domain}"

  netbird_config = sensitive(yamlencode({
    server = {
      listenAddress  = ":${local.netbird_ports.server}"
      exposedAddress = "${local.netbird_url}:443"
      authSecret     = random_password.netbird_auth_secret.result
      metricsPort    = local.netbird_ports.metrics

      stuns = [{ uri = "stun:stun.cloudflare.com:3478" }]

      disableAnonymousMetrics = true

      auth = {
        issuer                     = "${local.netbird_url}/oauth2"
        localAuthDisabled          = true
        signKeyRefreshEnabled      = true
        sessionCookieEncryptionKey = random_bytes.netbird_session_key.base64
        dashboardRedirectURIs = [
          "${local.netbird_url}/nb-auth",
          "${local.netbird_url}/nb-silent-auth",
        ]
        cliRedirectURIs = ["http://localhost:53000/"]
      }

      reverseProxy = {
        trustedHTTPProxies = var.trusted_proxies
        trustedPeers       = var.trusted_proxies
      }

      store = {
        engine        = "sqlite"
        encryptionKey = random_bytes.netbird_store_key.base64
      }
    }
  }))
}

resource "random_password" "netbird_auth_secret" {
  length  = 44
  special = false
}

resource "random_bytes" "netbird_session_key" {
  length = 32
}

resource "random_bytes" "netbird_store_key" {
  length = 32
}

resource "incus_storage_volume" "netbird_data" {
  name   = "netbird-data"
  pool   = "linstor"
  config = var.snapshots
}

resource "incus_instance" "netbird" {
  name = "netbird"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "docker:netbirdio/netbird-server:${var.versions.server}"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/var/lib/netbird"
      pool   = incus_storage_volume.netbird_data.pool
      source = incus_storage_volume.netbird_data.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.netbird.nic
  }

  file {
    content            = local.netbird_config
    target_path        = "/etc/netbird/config.yaml"
    mode               = "0600"
    create_directories = true
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.NB_LOG_FORMAT" = "json"

    "oci.entrypoint" = "/bin/sh -c 'while [ ! -f /etc/netbird/config.yaml ]; do sleep 1; done; exec /go/bin/netbird-server --config /etc/netbird/config.yaml'"
  }
}

resource "null_resource" "netbird_restart" {
  triggers = {
    config   = nonsensitive(sha1(local.netbird_config))
    instance = sha1(jsonencode(incus_instance.netbird.config))
  }

  provisioner "local-exec" {
    command = "incus restart ${incus_instance.netbird.name}"
  }
}

resource "incus_instance" "netbird_dashboard" {
  name = "netbird-dashboard"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "docker:netbirdio/dashboard:v${var.versions.dashboard}"

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.netbird_dashboard.nic
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.NETBIRD_MGMT_API_ENDPOINT"      = local.netbird_url
    "environment.NETBIRD_MGMT_GRPC_API_ENDPOINT" = local.netbird_url
    "environment.AUTH_AUTHORITY"                 = "${local.netbird_url}/oauth2"
    "environment.AUTH_CLIENT_ID"                 = "netbird-dashboard"
    "environment.AUTH_AUDIENCE"                  = "netbird-dashboard"
    "environment.AUTH_SUPPORTED_SCOPES"          = "openid profile email groups"
    "environment.AUTH_REDIRECT_URI"              = "/nb-auth"
    "environment.AUTH_SILENT_REDIRECT_URI"       = "/nb-silent-auth"
    "environment.USE_AUTH0"                      = "false"
  }
}

resource "null_resource" "netbird_dashboard_restart" {
  triggers = {
    config = sha1(jsonencode(incus_instance.netbird_dashboard.config))
  }

  provisioner "local-exec" {
    command = "incus restart ${incus_instance.netbird_dashboard.name}"
  }
}

output "url" {
  description = "Where clients and the dashboard reach NetBird"
  value       = local.netbird_url
}

output "api_address" {
  description = "NetBird management API, only reachable inside the cluster"
  value       = "${var.addresses.netbird.ipv4}:${local.netbird_ports.server}"
}

output "metrics_address" {
  description = "Prometheus metrics of management, signal and relay, only reachable inside the cluster"
  value       = "${var.addresses.netbird.ipv4}:${local.netbird_ports.metrics}"
}

output "probes" {
  value = [
    "${local.netbird_url}/",
    "${local.netbird_url}/oauth2/.well-known/openid-configuration",
  ]
}

output "backups" {
  value = {
    netbird = {
      volumes = {
        (incus_storage_volume.netbird_data.name) = {}
      }
    }
  }
}

output "ingress" {
  value = {
    name        = "netbird"
    public      = ["vpn.${var.public_domain}"]
    resolve_via = "frp"
    caddy       = <<-EOT
			vpn.${var.public_domain} {
				@grpc header Content-Type application/grpc*
				reverse_proxy @grpc h2c://${var.addresses.netbird.ipv4}:${local.netbird_ports.server}

				@server path /relay* /ws-proxy/* /api/* /oauth2/*
				reverse_proxy @server ${var.addresses.netbird.ipv4}:${local.netbird_ports.server}

				reverse_proxy ${var.addresses.netbird_dashboard.ipv4}:${local.netbird_ports.dashboard}
			}
    EOT
  }
}
