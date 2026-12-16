locals {
  timezone = "Asia/Tokyo"
  domain   = "hosaka.test"
  gateway  = "10.20.0.1"
  prefix   = 24

  # extra disks by device name, their by-id name is scsi-0QEMU_QEMU_HARDDISK_incus_<name>, a spare is
  # left out of the cluster until a scenario adds it
  nodes = {
    node-1 = { address = "10.20.0.101", hwaddr = "02:7e:57:00:01:01", linstor = "20GiB" }
    node-2 = { address = "10.20.0.102", hwaddr = "02:7e:57:00:01:02", linstor = "20GiB" }
    node-3 = { address = "10.20.0.103", hwaddr = "02:7e:57:00:01:03", linstor = "20GiB" }
    node-4 = {
      address = "10.20.0.104"
      hwaddr  = "02:7e:57:00:01:04"
      zpools = {
        nas = { type = "zfs-raidz2", disks = { hdd1 = "8GiB", hdd2 = "8GiB", hdd3 = "8GiB", hdd4 = "8GiB", hdd5 = "8GiB" } }
        ssd = { type = "zfs-raidz1", disks = { ssd1 = "8GiB", ssd2 = "8GiB" } }
      }
    }
    node-5 = { address = "10.20.0.105", hwaddr = "02:7e:57:00:01:05", linstor = "20GiB", spare = true }
  }

  disks = merge([
    for node, n in local.nodes : merge(
      can(n.linstor) ? { "${node}-linstor" = { node = node, name = "linstor", size = n.linstor } } : {},
      [
        for pool in values(try(n.zpools, {})) :
        { for name, size in pool.disks : "${node}-${name}" => { node = node, name = name, size = size } }
      ]...
    )
  ]...)

  # the LINSTOR controller's pinned MAC, see linstor/linstor.tf
  linstor_controller = { hwaddr = "10:66:6a:3f:16:7a", address = "10.20.0.173" }
}

resource "incus_project" "test" {
  name        = "selfhosted-test"
  description = "Throwaway IncusOS cluster for rehearsing cluster work"

  config = {
    "features.profiles"        = "true"
    "features.storage.volumes" = "true"
    "features.networks"        = "false"
  }
}

resource "incus_storage_pool" "test" {
  name   = "selfhosted-test"
  driver = "btrfs"

  config = {
    size = var.pool_size
  }
}

# plays the router: NAT, DNS and DHCP for whatever on the cluster's lan has no static address
resource "incus_network" "lan" {
  name = "testlan"
  type = "bridge"

  config = {
    "ipv4.address"     = "${local.gateway}/${local.prefix}"
    "ipv4.nat"         = "true"
    "ipv4.dhcp.ranges" = "10.20.0.150-10.20.0.199"
    "ipv6.address"     = "none"
    "raw.dnsmasq"      = "dhcp-host=${local.linstor_controller.hwaddr},${local.linstor_controller.address}"
    "bridge.mtu"       = "9000"
  }
}

resource "incus_storage_volume" "disk" {
  for_each = local.disks

  name         = each.key
  pool         = incus_storage_pool.test.name
  project      = incus_project.test.name
  content_type = "block"

  config = {
    size = each.value.size
  }
}

resource "incus_instance" "node" {
  for_each = local.nodes

  name    = each.key
  type    = "virtual-machine"
  project = incus_project.test.name
  running = false

  config = {
    "security.secureboot"                         = tostring(var.secureboot)
    "limits.cpu"                                  = tostring(var.cpus)
    "limits.memory"                               = var.memory
    "systemd.credential.fully-enable-incus-agent" = "true"
  }

  device {
    name = "root"
    type = "disk"
    properties = {
      path = "/"
      pool = incus_storage_pool.test.name
      size = "50GiB"
    }
  }

  device {
    name       = "vtpm"
    type       = "tpm"
    properties = {}
  }

  device {
    name = "eth0"
    type = "nic"
    properties = {
      network = incus_network.lan.name
      hwaddr  = each.value.hwaddr
    }
  }

  dynamic "device" {
    for_each = { for key, disk in local.disks : disk.name => key if disk.node == each.key }

    content {
      name = device.key
      type = "disk"
      properties = {
        pool   = incus_storage_pool.test.name
        source = incus_storage_volume.disk[device.value].name
      }
    }
  }

  lifecycle {
    ignore_changes = [running, config["security.secureboot"]]
  }
}

# taken before the first start, so an install restores a blank disk, TPM and firmware variables instead of replacing
# the VM, which would delete its other snapshots
resource "incus_instance_snapshot" "empty" {
  for_each = local.nodes

  name     = "empty"
  instance = incus_instance.node[each.key].name
  project  = incus_project.test.name
}
