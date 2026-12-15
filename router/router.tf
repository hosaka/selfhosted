locals {
  # names below the public domain that the LAN resolves locally, add new ones here
  local_hosts = merge(
    { for name, node in var.nodes : name => [node.address] },
    {
      # every member serves the cluster API, the incus client tries each address until one answers
      (var.cluster_name) = [for node in values(var.nodes) : node.address]
      "eth"              = [var.tessier_address]
    },
  )

  dhcp = templatefile("${path.module}/dhcp.tftpl", {
    nodes           = var.nodes
    tessier_address = var.tessier_address
    dns_overrides = merge(
      { for name, addresses in local.local_hosts : "${name}.${var.public_domain}" => addresses },
      { for name in var.caddy_names : name => [var.caddy_address] },
    )
  })

  network = templatefile("${path.module}/network.tftpl", {
    address     = split("/", var.gateway)[0]
    netmask     = cidrnetmask(var.gateway)
    ovn_network = cidrhost(var.ovn.subnet, 0)
    ovn_netmask = cidrnetmask(var.ovn.subnet)
    ovn_router  = var.ovn.router
  })
}

resource "openwrt_configfile" "dhcp" {
  name    = "dhcp"
  content = local.dhcp

  lifecycle {
    prevent_destroy = true
  }
}

resource "openwrt_configfile" "network" {
  name    = "network"
  content = local.network

  lifecycle {
    prevent_destroy = true
  }
}

resource "openwrt_configfile" "firewall" {
  name    = "firewall"
  content = file("${path.module}/firewall")

  lifecycle {
    prevent_destroy = true
  }
}

resource "openwrt_configfile" "stubby" {
  name    = "stubby"
  content = file("${path.module}/stubby")

  lifecycle {
    prevent_destroy = true
  }
}
