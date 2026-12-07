locals {
  dns_address = split("/", var.gateway)[0]
}

data "netbird_group" "all" {
  name = "All"
}

resource "netbird_identity_provider" "authelia" {
  name          = "Authelia"
  type          = "oidc"
  issuer        = "https://auth.${var.public_domain}"
  client_id     = var.secrets.oidc_client_id
  client_secret = var.secrets.oidc_client_secret
}

resource "netbird_network" "home" {
  name        = "home"
  description = "LAN and cluster network, entered through a routing peer in routers"
}

resource "netbird_network_router" "home" {
  network_id  = netbird_network.home.id
  peer_groups = [netbird_group.routers.id]
  masquerade  = true
}

resource "netbird_group" "caddy" {
  name = "caddy"
}

resource "netbird_network_resource" "caddy" {
  network_id  = netbird_network.home.id
  name        = "caddy"
  description = "Caddy LAN listener, where every site name points"
  address     = "${var.caddy_address}/32"
  groups      = [netbird_group.caddy.id]
}

resource "netbird_group" "router_dns" {
  name = "router-dns"
}

resource "netbird_network_resource" "router_dns" {
  network_id  = netbird_network.home.id
  name        = "router-dns"
  description = "dnsmasq on the router, answers site names with address from Caddy"
  address     = "${local.dns_address}/32"
  groups      = [netbird_group.router_dns.id]
}

resource "netbird_posture_check" "off_lan" {
  name        = "off-lan"
  description = "Devices on the home network reach Caddy and the router directly"

  peer_network_range_check {
    action = "deny"
    ranges = [cidrsubnet(var.gateway, 0, 0)]
  }
}

resource "netbird_policy" "devices" {
  for_each = {
    caddy = {
      description = "VPN devices reach sites through Caddy, so they get what the LAN gets"
      protocol    = "tcp"
      port        = "443"
      group       = netbird_group.caddy.id
    }
    router-dns-udp = {
      description = "VPN devices resolve the match domains through the router, over UDP"
      protocol    = "udp"
      port        = "53"
      group       = netbird_group.router_dns.id
    }
    router-dns-tcp = {
      description = "VPN devices resolve the match domains through the router, over TCP"
      protocol    = "tcp"
      port        = "53"
      group       = netbird_group.router_dns.id
    }
  }

  name                  = "devices-${each.key}"
  description           = each.value.description
  source_posture_checks = [netbird_posture_check.off_lan.id]

  rule {
    name          = "devices-${each.key}"
    protocol      = each.value.protocol
    ports         = [each.value.port]
    sources       = [data.netbird_group.all.id]
    destinations  = [each.value.group]
    bidirectional = false
  }
}

resource "netbird_nameserver_group" "home" {
  name        = "home"
  description = "Site names VPN devices resolve through the router instead of public DNS"
  groups      = [data.netbird_group.all.id]
  domains     = var.match_domains
  primary     = false

  nameservers = [{ ip = local.dns_address }]
}
