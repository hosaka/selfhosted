locals {
  # names below the public domain that the LAN resolves locally, add new ones here
  local_hosts = merge(
    { for key, node in var.cluster : node.target => node.ipv4_address if key != "name" },
    {
      # any member serves the cluster API, node-1 is just one of them, for no special reason
      (var.cluster.name) = var.cluster.node-1.ipv4_address
      "eth"              = var.tessier_address
    },
  )

  dhcp = templatefile("${path.module}/dhcp.tftpl", {
    cluster         = var.cluster
    tessier_address = var.tessier_address
    dns_overrides = merge(
      { for name, address in local.local_hosts : "${name}.${var.public_domain}" => address },
      { for name in var.caddy_names : name => var.caddy_address },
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
