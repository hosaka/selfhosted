locals {
  snikket_ports = {
    api     = 5280
    c2s     = 5222
    s2s     = 5269
    proxy65 = 5000
    webui   = 5765
    # AV negotiation and discovery proxy (STUN/TURN)
    stun = 3478
    turn = 3479
    # AV negotiation and discovery proxy over TLS (STUNS/TURNS)
    stuns = 5349
    turns = 5350
    # AV data proxy (TURN data)
    turn_min = 60000
    turn_max = 60010
  }

  # Caddy serves their certificates to snikket-server on this port, see fetch-certs.tftpl
  certs_port = 2021
  cert_names = ["chat.${var.public_domain}", "groups.chat.${var.public_domain}", "share.chat.${var.public_domain}"]
}

# see: https://github.com/snikket-im/snikket-server
# see: https://snikket.org/service/help/advanced/firewall/
# see: https://snikket.org/service/help/advanced/reverse_proxy/

resource "incus_storage_volume" "snikket_data" {
  name = "snikket-data"
  pool = "linstor"

  config = var.snapshots
}

resource "incus_instance" "snikket_server" {
  name = "snikket-server"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "docker:snikket/snikket-server:${var.versions.snikket}"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/snikket"
      pool   = incus_storage_volume.snikket_data.pool
      source = incus_storage_volume.snikket_data.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.snikket_server.nic
  }

  wait_for {
    type = "ipv4"
  }

  file {
    content = templatefile("${path.module}/fetch-certs.tftpl", {
      names = join(", ", [for name in local.cert_names : "\"${name}\""])
      caddy = "http://${var.caddy_address}:${local.certs_port}"
    })
    target_path = "/etc/cron.daily/fetch-certs"
    mode        = "0755"
  }

  config = {
    "environment.SNIKKET_DOMAIN"                        = "chat.${var.public_domain}"
    "environment.SNIKKET_ADMIN_EMAIL"                   = "admin@${var.public_domain}"
    "environment.SNIKKET_SITE_NAME"                     = "Sneaky Parakeet"
    "environment.SNIKKET_TWEAK_INTERNAL_HTTP_INTERFACE" = "0.0.0.0"
    "environment.SNIKKET_TWEAK_INTERNAL_HTTP_PORT"      = "${local.snikket_ports.api}"
    "environment.SNIKKET_TWEAK_STORAGE"                 = "sqlite"
    "environment.SNIKKET_TWEAK_TURNSERVER_MIN_PORT"     = "${local.snikket_ports.turn_min}"
    "environment.SNIKKET_TWEAK_TURNSERVER_MAX_PORT"     = "${local.snikket_ports.turn_max}"
    # currently defaults to `modern` which breaks iOS Snikket client login
    "environment.SNIKKET_TLS_PROFILE" = "intermediate"
    # disable support for legacy SASL, requiring all clients to support SASL2
    # increases security and speed, but a lot of clients do not have SASL2 support
    # "environment.SNIKKET_TWEAK_REQUIRE_SASL2" = "1"
    "environment.SNIKKET_UPDATE_CHECK" = "0"
  }
}

resource "incus_instance" "snikket_web" {
  name = "snikket-web"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "docker:snikket/snikket-web-portal:${var.versions.snikket}"

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.snikket_web.nic
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.SNIKKET_DOMAIN"                               = "chat.${var.public_domain}"
    "environment.SNIKKET_SITE_NAME"                            = "Sneaky Parakeet"
    "environment.SNIKKET_TWEAK_PORTAL_INTERNAL_HTTP_INTERFACE" = "0.0.0.0"
    "environment.SNIKKET_TWEAK_PORTAL_INTERNAL_HTTP_PORT"      = "${local.snikket_ports.webui}"
    # should point to the same port as SNIKKET_TWEAK_INTERNAL_HTTP_PORT
    "environment.SNIKKET_WEB_PROSODY_ENDPOINT" = "http://${var.addresses.snikket_server.ipv4}:${local.snikket_ports.api}"
  }

  depends_on = [incus_instance.snikket_server]
}

output "probes" {
  value = [
    "https://chat.${var.public_domain}/",
    "https://groups.chat.${var.public_domain}/",
    "https://share.chat.${var.public_domain}/",
  ]
}

output "dns" {
  value = {
    "chat.${var.public_domain}"        = { type = "A" }
    "groups.chat.${var.public_domain}" = { type = "CNAME", value = "chat.${var.public_domain}" }
    "share.chat.${var.public_domain}"  = { type = "CNAME", value = "chat.${var.public_domain}" }
  }
}

output "backups" {
  value = {
    snikket = {
      volumes = {
        (incus_storage_volume.snikket_data.name) = {}
      }
    }
  }
}

output "ingress" {
  value = {
    name = "snikket"
    public = [
      "chat.${var.public_domain}",
      "groups.chat.${var.public_domain}",
      "share.chat.${var.public_domain}",
    ]
    resolve_via = "frp"
    caddy       = <<-EOT
			chat.${var.public_domain}, groups.chat.${var.public_domain}, share.chat.${var.public_domain} {
				# own certificates instead of the wildcard, snikket-server gets their keys from the site below
				tls force_automate

				# Prosody endpoints on the chat and share*/upload domain
				@prosody path /upload* /admin_api* /invites_api* /invites_bootstrap* /http-bind* /xmpp-websocket* /.well-known/host-meta /.well-known/host-meta.json
				handle @prosody {
					reverse_proxy ${var.addresses.snikket_server.ipv4}:${local.snikket_ports.api}
				}

				# everything else goes to web portal
				handle {
					reverse_proxy ${var.addresses.snikket_web.ipv4}:${local.snikket_ports.webui}
				}
			}

			# the certificates for snikket-server fetch-certs script, stays inside the cluster
			:${local.certs_port} {
				@prosody {
					remote_ip ${var.addresses.snikket_server.ipv4}
					path ${join(" ", flatten([for name in local.cert_names : ["/${name}/${name}.crt", "/${name}/${name}.key"]]))}
				}
				handle @prosody {
					root * /config/caddy/certificates/acme-v02.api.letsencrypt.org-directory
					file_server
				}
				handle {
					respond 403
				}
			}
    EOT

    frpc = <<-EOT
    [[proxies]]
    name = "snikket-xmpp-c2s"
    type = "tcp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = ${local.snikket_ports.c2s}
    remotePort = ${local.snikket_ports.c2s}

    [[proxies]]
    name = "snikket-xmpp-s2s"
    type = "tcp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = ${local.snikket_ports.s2s}
    remotePort = ${local.snikket_ports.s2s}

    [[proxies]]
    name = "snikket-proxy65"
    type = "tcp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = ${local.snikket_ports.proxy65}
    remotePort = ${local.snikket_ports.proxy65}

    [[proxies]]
    name = "snikket-stun-tcp"
    type = "tcp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = 3478
    remotePort = 3478

    [[proxies]]
    name = "snikket-stun-udp"
    type = "udp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = 3478
    remotePort = 3478

    [[proxies]]
    name = "snikket-turn-tcp"
    type = "tcp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = 3479
    remotePort = 3479

    [[proxies]]
    name = "snikket-turn-udp"
    type = "udp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = 3479
    remotePort = 3479

    [[proxies]]
    name = "snikket-stuns-tcp"
    type = "tcp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = 5349
    remotePort = 5349

    [[proxies]]
    name = "snikket-stuns-udp"
    type = "udp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = 5349
    remotePort = 5349

    [[proxies]]
    name = "snikket-turns-tcp"
    type = "tcp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = 5350
    remotePort = 5350

    [[proxies]]
    name = "snikket-turns-udp"
    type = "udp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = 5350
    remotePort = 5350

    {{- range $_, $v := parseNumberRangePair "60000-60010" "60000-60010" }}
    [[proxies]]
    name = "snikket-data-{{ $v.First }}"
    type = "udp"
    localIP = "${var.addresses.snikket_server.ipv4}"
    localPort = {{ $v.First }}
    remotePort = {{ $v.Second }}
    {{- end }}
    EOT
  }
}
