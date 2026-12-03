locals {
  whoami_ports = {
    http = 80
  }
}

resource "incus_instance" "whoami" {
  name = "whoami"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:traefik/whoami:v${var.versions.whoami}"

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.whoami.nic
  }

  wait_for {
    type = "ipv4"
  }
}

output "probes" {
  value = [
    "https://whoami.${var.public_domain}/",
  ]
}

output "ingress" {
  value = {
    name        = "whoami"
    public      = ["whoami.${var.public_domain}"]
    resolve_via = "frp"
    caddy       = <<-EOT
		whoami.${var.public_domain} {
			reverse_proxy ${var.addresses.whoami.ipv4}:${local.whoami_ports.http}
		}
    EOT
  }
}
