locals {
  # every node's per-member pool and network config, members or not, shaped like the cluster's member_config,
  # just bootstrap join answers with it
  member_config = {
    for node in ["node-1", "node-2", "node-3", "node-4"] : var.cluster[node].target => {
      network = {
        lan = { parent = var.cluster.uplink }
      }
      storage-pool = {
        local   = { source = "local/incus" }
        nas     = { source = node == "node-4" ? "nas/incus" : "local/nas" }
        ssd     = { source = node == "node-4" ? "ssd/incus" : "local/ssd" }
        linstor = { source = "linstor" }
      }
    }
  }
}

resource "incus_storage_pool" "nas_per_node" {
  for_each = { for m in keys(local.members) : m => local.member_config[m].storage-pool.nas }

  name   = "nas"
  driver = "zfs"
  target = each.key

  config = each.value

  lifecycle {
    ignore_changes = [
      # Incus changes the source behind the scenes so we ignore these changes.
      config["source"],
    ]
  }
}

import {
  for_each = local.imported_members
  to       = incus_storage_pool.nas_per_node[each.key]
  id       = "nas,target=${each.key}"
}

resource "incus_storage_pool" "nas" {
  name        = "nas"
  driver      = "zfs"
  description = "NAS storage pool (raidz2 on HDDs)"

  config = {
  }

  depends_on = [
    incus_storage_pool.nas_per_node
  ]
}

resource "incus_storage_pool" "ssd_per_node" {
  for_each = { for m in keys(local.members) : m => local.member_config[m].storage-pool.ssd }

  name   = "ssd"
  driver = "zfs"
  target = each.key

  config = each.value

  lifecycle {
    ignore_changes = [
      # Incus changes the source behind the scenes so we ignore these changes.
      config["source"],
    ]
  }
}

import {
  for_each = local.imported_members
  to       = incus_storage_pool.ssd_per_node[each.key]
  id       = "ssd,target=${each.key}"
}

resource "incus_storage_pool" "ssd" {
  name        = "ssd"
  driver      = "zfs"
  description = "Scratch storage pool (raidz1 on SSDs)"

  config = {
  }

  depends_on = [
    incus_storage_pool.ssd_per_node
  ]
}

resource "incus_storage_pool" "local_per_node" {
  for_each = { for m in keys(local.members) : m => local.member_config[m].storage-pool.local }

  name   = "local"
  driver = "zfs"
  target = each.key

  config = each.value

  lifecycle {
    ignore_changes = [
      # Incus changes the source behind the scenes so we ignore these changes.
      config["source"],
    ]
  }
}

import {
  for_each = local.imported_members
  to       = incus_storage_pool.local_per_node[each.key]
  id       = "local,target=${each.key}"
}

resource "incus_storage_pool" "local" {
  name        = "local"
  driver      = "zfs"
  description = "Local storage pool (on system drive)"

  config = {
  }

  depends_on = [
    incus_storage_pool.local_per_node
  ]
}

resource "null_resource" "post_storage_pools" {
  depends_on = [
    incus_storage_pool.local,
    incus_storage_pool.nas,
    incus_storage_pool.ssd,
  ]
}

