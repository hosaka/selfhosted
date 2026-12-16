locals {
  ovn_router  = "10.20.0.240"
  ovn_central = { node-1 = "10.20.0.241", node-2 = "10.20.0.242", node-3 = "10.20.0.243" }
  southbound  = join(",", [for address in values(local.ovn_central) : "tcp:${address}:6642"])

  # the VM disks' by-id names
  disk_id = "scsi-0QEMU_QEMU_HARDDISK_incus_"

  # each node's directory in incus/, a spare's is rendered aside for the scenario that adds it
  node_files = {
    for name, node in local.nodes : name => {
      "incus/${name}/install.yml" = yamlencode({ target = { id = "${local.disk_id}root", bus = "scsi" } })
      "incus/${name}/network.yml" = templatefile("${path.module}/templates/network.yml.tftpl", {
        hostname = name
        domain   = local.domain
        timezone = local.timezone
        hwaddr   = node.hwaddr
        address  = "${node.address}/${local.prefix}"
        gateway  = local.gateway
      })
      "incus/${name}/services.yml" = templatefile("${path.module}/templates/services.yml.tftpl", {
        database = local.southbound
        address  = node.address
      })
      "incus/${name}/node.yml" = join("\n", [
        "# read by tofu and the bootstrap recipes, not an IncusOS seed",
        yamlencode(merge(
          can(node.linstor) ? { linstor_drive = "/dev/disk/by-id/${local.disk_id}linstor" } : {},
          can(node.zpools) ? {
            zpools = [
              for pool, zpool in node.zpools :
              { name = pool, type = zpool.type, devices = [for disk in keys(zpool.disks) : "/dev/disk/by-id/${local.disk_id}${disk}"] }
            ]
          } : {},
          {
            sources = {
              for pool in ["nas", "ssd"] : pool => contains(keys(try(node.zpools, {})), pool) ? "${pool}/incus" : "local/${pool}"
            }
          },
        )),
      ])
    }
  }

  # paths in the repository, laid over the staged copy
  rendered = merge(
    {
      "environment.auto.tfvars" = templatefile("${path.module}/templates/environment.auto.tfvars.tftpl", {
        timezone    = local.timezone
        domain      = local.domain
        gateway     = "${local.gateway}/${local.prefix}"
        ovn_router  = local.ovn_router
        ovn_central = local.ovn_central
      })
      # production keeps both in the encrypted secrets, the test applies read only what the ups module's
      # secondaries validation checks, even under targets
      "secrets.auto.tfvars" = <<-EOT
        secrets = {
          ups = { tessier = "placeholder" }
        }
        dns = { mx = [], txt = {}, cname = {} }
      EOT
      "backend_override.tf" = templatefile("${path.module}/templates/backend_override.tf.tftpl", {
        path = "${var.out}/state/terraform.tfstate"
      })
      "incus/incus.yml"               = templatefile("${path.module}/templates/incus.yml.tftpl", { certificate = var.client_certificate })
      "incus/update.yml"              = file("${path.module}/templates/update.yml")
      "incus/node-4/applications.yml" = file("${path.module}/templates/applications.yml")
    },
    # the decrypted keys production reads with file(), which every plan evaluates, targets or not
    {
      for path in ["auth/private.pem", "backups/backup.key", "forgejo/signing.key", "metrics/metrics.key", "ups/ups.key"] :
      path => "placeholder, nothing the test applies reads it\n"
    },
    merge([for name, files in local.node_files : files if !try(local.nodes[name].spare, false)]...),
  )
}

resource "local_file" "rendered" {
  for_each = local.rendered

  filename        = "${var.out}/rendered/${each.key}"
  content         = each.value
  file_permission = "0644"
}

resource "local_file" "spare" {
  for_each = merge([for name, files in local.node_files : files if try(local.nodes[name].spare, false)]...)

  filename        = "${var.out}/spares/${each.key}"
  content         = each.value
  file_permission = "0644"
}
