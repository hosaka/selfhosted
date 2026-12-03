locals {
  lidarr_ports = {
    webui = 8686
  }

  lidarr_caddy = <<-EOT
  lidarr.${var.public_domain}, lidarr.${var.private_domain} {
  	reverse_proxy ${var.addresses.lidarr.ipv4}:${local.lidarr_ports.webui}
  }
  EOT
}

resource "incus_storage_volume" "lidarr_data" {
  name = "lidarr-data"
  pool = "linstor"

  config = merge({
    "initial.uid" = "1000"
    "initial.gid" = "1000"
  }, var.snapshots)
}

resource "incus_instance" "lidarr" {
  name = "lidarr"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:hotio/lidarr:testing-${var.versions.lidarr}"

  device {
    name = "config"
    type = "disk"
    properties = {
      path   = "/config"
      pool   = incus_storage_volume.lidarr_data.pool
      source = incus_storage_volume.lidarr_data.name
    }
  }

  device {
    name = "media"
    type = "disk"
    properties = {
      path   = "/data/media"
      pool   = var.media_pool
      source = var.media_source
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.lidarr.nic
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.LIDARR__AUTH__APIKEY"            = sensitive(var.secrets.lidarr_api_key)
    "environment.LIDARR__SERVER__ALLOWEDHOSTS"    = "lidarr.${var.public_domain},lidarr.${var.private_domain},${var.addresses.lidarr.ipv4}"
    "environment.LIDARR__SERVER__TRUSTEDNETWORKS" = "${var.proxy_address}/32"
    "environment.TZ"                              = var.timezone
  }
}

resource "null_resource" "lidarr_restart" {
  triggers = {
    config = nonsensitive(sha1(jsonencode(incus_instance.lidarr.config)))
  }

  provisioner "local-exec" {
    command = "incus restart ${incus_instance.lidarr.name}"
  }
}
