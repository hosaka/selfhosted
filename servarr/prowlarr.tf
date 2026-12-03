locals {
  prowlarr_ports = {
    webui = 9696
  }

  prowlarr_caddy = <<-EOT
  prowlarr.${var.public_domain}, prowlarr.${var.private_domain} {
  	reverse_proxy ${var.addresses.prowlarr.ipv4}:${local.prowlarr_ports.webui}
  }
  EOT
}

resource "incus_storage_volume" "prowlarr_data" {
  name = "prowlarr-data"
  pool = "linstor"

  config = merge({
    "initial.uid" = "1000"
    "initial.gid" = "1000"
  }, var.snapshots)
}

resource "incus_instance" "prowlarr" {
  name = "prowlarr"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:hotio/prowlarr:release-${var.versions.prowlarr}"

  device {
    name = "config"
    type = "disk"
    properties = {
      path   = "/config"
      pool   = incus_storage_volume.prowlarr_data.pool
      source = incus_storage_volume.prowlarr_data.name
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
    properties = var.addresses.prowlarr.nic
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.PROWLARR__AUTH__APIKEY"            = sensitive(var.secrets.prowlarr_api_key)
    "environment.PROWLARR__SERVER__ALLOWEDHOSTS"    = "prowlarr.${var.public_domain},prowlarr.${var.private_domain},${var.addresses.prowlarr.ipv4}"
    "environment.PROWLARR__SERVER__TRUSTEDNETWORKS" = "${var.proxy_address}/32"
    "environment.TZ"                                = var.timezone
  }
}

resource "null_resource" "prowlarr_restart" {
  triggers = {
    config = nonsensitive(sha1(jsonencode(incus_instance.prowlarr.config)))
  }

  provisioner "local-exec" {
    command = "incus restart ${incus_instance.prowlarr.name}"
  }
}
