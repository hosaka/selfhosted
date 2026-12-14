locals {
  ovn_router  = "10.20.0.240"
  ovn_central = { node-1 = "10.20.0.241", node-2 = "10.20.0.242", node-3 = "10.20.0.243" }
  southbound  = join(",", [for address in values(local.ovn_central) : "tcp:${address}:6642"])

  # production's layout from incus/node-*/pools.yml, over the VM disks
  storage = {
    node-1 = { pools = [], volumes = local.member_volumes }
    node-2 = { pools = [], volumes = local.member_volumes }
    node-3 = { pools = [], volumes = local.member_volumes }
    node-4 = {
      pools = [
        { name = "nas", type = "zfs-raidz2", devices = ["hdd1", "hdd2", "hdd3", "hdd4", "hdd5"] },
        { name = "ssd", type = "zfs-raidz1", devices = ["ssd1", "ssd2"] },
      ]
      volumes = [
        { pool = "nas", name = "incus", use = "incus" },
        { pool = "ssd", name = "incus", use = "incus" },
      ]
    }
  }
  member_volumes = [
    { pool = "local", name = "nas", use = "incus" },
    { pool = "local", name = "ssd", use = "incus" },
  ]

  # paths in the repository, laid over the staged copy
  rendered = merge(
    {
      "environment.auto.tfvars" = templatefile("${path.module}/templates/environment.auto.tfvars.tftpl", {
        timezone    = local.timezone
        domain      = local.domain
        gateway     = "${local.gateway}/${local.prefix}"
        nodes       = local.nodes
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
    merge([
      for name, node in local.nodes : {
        "incus/${name}/install.yml" = file("${path.module}/templates/install.yml")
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
        "incus/${name}/pools.yml" = templatefile("${path.module}/templates/pools.yml.tftpl", local.storage[name])
      }
    ]...),
  )
}

resource "local_file" "rendered" {
  for_each = local.rendered

  filename        = "${var.out}/rendered/${each.key}"
  content         = each.value
  file_permission = "0644"
}
