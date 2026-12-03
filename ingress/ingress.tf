locals {
  frpc_ports = {
    webui     = 7400
    dashboard = 7500
    metrics   = 7501
  }

  caddy_ports = {
    http      = 80
    https     = 443
    frp_http  = 8080
    frp_https = 8443
    metrics   = 2020
  }

  # same shape as the other modules' ingress outputs,
  # all attributes have to be set since it skips var.services defaults
  ingress = [
    {
      name        = "frps"
      public      = ["frp.${var.public_domain}"]
      resolve_via = "frp"
      caddy_apex  = ""
      caddy       = <<-EOT
				# frps dashboard on the VPS, through frpc's stcp visitor
				frp.${var.public_domain} {
					reverse_proxy ${var.addresses.frpc.ipv4}:${local.frpc_ports.dashboard}
				}
      EOT
    },
    {
      name        = "frpc"
      public      = []
      resolve_via = "local"
      caddy_apex  = ""
      caddy       = <<-EOT
				# frpc's own web UI has no login, so it stays off the public list
				frpc.${var.public_domain}, frp.${var.private_domain} {
					reverse_proxy ${var.addresses.frpc.ipv4}:${local.frpc_ports.webui}
				}
      EOT
    },
  ]

  # a public name in a site's address list gets a second address on frpc's port,
  # `x.example.com {` becomes `x.example.com, x.example.com:8443 {`
  services = [
    for s in concat(local.ingress, var.services) : merge(s, {
      caddy = length(s.public) == 0 ? s.caddy : replace(
        s.caddy,
        "/(?m)(^[ \\t]*|[ \\t])(${join("|", [for name in s.public : replace(name, ".", "\\.")])})([ \\t]*(?:,|\\{[ \\t]*$))/",
        "$1$2, $2:${local.caddy_ports.frp_https}$3",
      )
    })
  ]

  missing_public_sites = flatten([
    for s in local.services : [
      for name in s.public : name if !strcontains(s.caddy, "${name}:${local.caddy_ports.frp_https}")
    ]
  ])

  # every site name on the public domain, the router resolves them to Caddy on the LAN
  site_pattern = "(?m)^[ \\t]*([^\\s{#@(][^{#\\n]*?)[ \\t]*\\{[ \\t]*$"
  name_pattern = "^[a-z0-9-]+(\\.[a-z0-9-]+)*\\.${replace(var.public_domain, ".", "\\.")}$"

  local_names = sort(distinct(flatten([
    for s in concat(local.ingress, var.services) : [
      for site in regexall(local.site_pattern, s.caddy) : [
        for address in split(",", site[0]) : trimspace(address)
        if can(regex(local.name_pattern, trimspace(address))) && !endswith(trimspace(address), ".${var.private_domain}")
      ]
    ] if s.resolve_via == "local"
  ])))

  caddyfile = join("\n", concat(
    [templatefile("${path.module}/Caddyfile.tftpl", {
      acme_email     = sensitive(var.secrets.acme_email)
      desec_token    = sensitive(var.desec_token)
      public_domain  = var.public_domain
      private_domain = var.private_domain
      services       = local.services
      metrics_port   = local.caddy_ports.metrics
      frp_http_port  = local.caddy_ports.frp_http
      frp_https_port = local.caddy_ports.frp_https
      frpc_ip        = var.addresses.frpc.ipv4
      caddy_ip       = var.addresses.caddy.ipv4
    })],
  ))

  frpc_toml = templatefile("${path.module}/frpc.toml.tftpl", {
    frp_server_addr           = var.secrets.frp_server_addr
    frp_auth_token            = sensitive(var.secrets.frp_auth_token)
    frps_dashboard_secret_key = sensitive(var.secrets.frps_dashboard_secret_key)
    caddy_ip                  = var.addresses.caddy.ipv4
    caddy_ports               = local.caddy_ports
    frpc_ports                = local.frpc_ports
    services                  = var.services
  })
}

resource "incus_instance" "frpc" {
  name = "frpc"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:fatedier/frpc:v${var.versions.frpc}"

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.frpc.nic
  }

  file {
    content            = local.frpc_toml
    target_path        = "/etc/frp/frpc.toml"
    mode               = "0600"
    create_directories = true
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "oci.entrypoint" = "/bin/sh -c 'while [ ! -f /etc/frp/frpc.toml ]; do sleep 1; done; exec /usr/bin/frpc --config /etc/frp/frpc.toml'"
  }
}

resource "incus_storage_volume" "caddy_data" {
  name = "caddy-data"
  pool = "linstor"

  config = merge({
    "initial.uid" = "1000"
    "initial.gid" = "1000"
  }, var.snapshots)
}

resource "incus_instance" "caddy" {
  name = "caddy"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:hosaka/caddy-desec:${var.versions.caddy}"

  device {
    name = "config"
    type = "disk"
    properties = {
      path   = "/config"
      pool   = incus_storage_volume.caddy_data.pool
      source = incus_storage_volume.caddy_data.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.caddy.nic
  }

  file {
    content            = local.caddyfile
    target_path        = "/etc/caddy/site/Caddyfile"
    mode               = "0600"
    create_directories = true
  }

  config = {
    "environment.TZ"            = var.timezone
    "environment.XDG_DATA_HOME" = "/config"
    "oci.entrypoint"            = "/bin/sh -c 'while [ ! -f /etc/caddy/site/Caddyfile ]; do sleep 1; done; exec caddy run --config /etc/caddy/site/Caddyfile --adapter caddyfile'"
  }

  lifecycle {
    precondition {
      condition     = length(local.missing_public_sites) == 0
      error_message = "Public names need a site with that address in the same service's caddy block: ${join(", ", local.missing_public_sites)}"
    }
  }
}

resource "null_resource" "caddy_reload" {
  triggers = {
    caddyfile = nonsensitive(sha1(local.caddyfile))
  }

  provisioner "local-exec" {
    command = "incus exec caddy -- caddy reload --config /etc/caddy/site/Caddyfile"
  }

  depends_on = [incus_instance.caddy]
}

resource "null_resource" "frpc_reload" {
  triggers = {
    config = nonsensitive(sha1(local.frpc_toml))
  }

  provisioner "local-exec" {
    command = "incus exec frpc -- frpc reload --config /etc/frp/frpc.toml"
  }

  depends_on = [incus_instance.frpc, null_resource.caddy_reload]
}

output "backups" {
  value = {
    caddy = {
      volumes = {
        (incus_storage_volume.caddy_data.name) = {
          excludes = ["caddy/locks", "caddy/last_clean.json", "caddy/autosave.json"]
        }
      }
    }
  }
}

output "caddy_metrics_address" {
  description = "Caddy's prometheus metrics endpoint, only reachable inside the cluster"
  value       = "${var.addresses.caddy.ipv4}:${local.caddy_ports.metrics}"
}

output "local_names" {
  description = "Names of Caddy's sites on the public domain, the router resolves them to Caddy on the LAN"
  value       = local.local_names
}

output "frps_metrics_address" {
  description = "The frps metrics endpoint, only reachable inside the cluster"
  value       = "${var.addresses.frpc.ipv4}:${local.frpc_ports.metrics}"
}
