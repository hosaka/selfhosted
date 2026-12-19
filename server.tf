resource "incus_server" "this_per_node" {
  for_each = local.members

  config = {
    "storage.backups_volume" = "local/backups"
    "storage.images_volume"  = "local/images"
    "storage.logs_volume"    = "local/logs"
  }

  depends_on = [
    null_resource.post_networks,
    null_resource.post_storage_pools,
    null_resource.post_storage_volumes,
  ]

  target = each.key
}

resource "incus_server" "this" {
  config = {
  }

  depends_on = [
    null_resource.post_profiles,
    null_resource.post_networks,
    null_resource.post_storage_pools,
    null_resource.post_storage_volumes,
    incus_server.this_per_node,
  ]
}

# IncusOS kernel configuration per member. Incus provider has no resource for this IncusOS API.
# btusb: node-4's MediaTek bluetooth chip has no firmware in IncusOS and retries several times a second.
resource "null_resource" "os_kernel" {
  for_each = local.members

  triggers = {
    target = each.key
    config = jsonencode({
      config = {
        blacklist_modules = ["btusb"]
      }
    })
  }

  provisioner "local-exec" {
    command = "incus query -X PUT --data '${self.triggers.config}' '/os/1.0/system/kernel?target=${self.triggers.target}'"
  }

  provisioner "local-exec" {
    when    = destroy
    command = "incus query -X PUT --data '{\"config\": {}}' '/os/1.0/system/kernel?target=${self.triggers.target}'"
  }
}

# Prevents IncusOS from downloading a newer incus-linstor application, so a reboot never starts a
# LINSTOR satellite the controller cannot run due to a version mismatch.
resource "null_resource" "os_linstor_pin" {
  for_each = local.members

  triggers = {
    target = each.key
    config = jsonencode({
      config = {
        pin_current_versions = true
      }
    })
  }

  provisioner "local-exec" {
    command = "incus query -X PUT --data '${self.triggers.config}' '/os/1.0/applications/incus-linstor?target=${self.triggers.target}'"
  }

  provisioner "local-exec" {
    when    = destroy
    command = "incus query -X PUT --data '{\"config\": {\"pin_current_versions\": false}}' '/os/1.0/applications/incus-linstor?target=${self.triggers.target}'"
  }
}

# IncusOS opens its fallback listener when Incus fails to start or the member boots the prior OS
# version. Without a fixed port it picks a random one that only the member's own screen shows.
resource "null_resource" "os_fallback_listener" {
  for_each = local.members

  triggers = {
    target = each.key
    config = jsonencode({
      config = {
        listen_address              = ":8445"
        trusted_client_certificates = [file("${path.root}/incus/client.crt")]
      }
    })
    reset = jsonencode({
      config = {
        trusted_client_certificates = [file("${path.root}/incus/client.crt")]
      }
    })
  }

  provisioner "local-exec" {
    command = "incus query -X PUT --data '${self.triggers.config}' '/os/1.0/system/fallback-listener?target=${self.triggers.target}'"
  }

  provisioner "local-exec" {
    when    = destroy
    command = "incus query -X PUT --data '${self.triggers.reset}' '/os/1.0/system/fallback-listener?target=${self.triggers.target}'"
  }
}

resource "null_resource" "post_server" {
  depends_on = [
    incus_server.this_per_node,
    incus_server.this,
  ]
}

