# LAN address of the router with its prefix length, e.g. 10.10.0.1/24
variable "gateway" {
  type = string
}

variable "cluster_name" {
  type = string
}

# Every node gets a static lease and a DNS record, the cluster name resolves to all of them
variable "nodes" {
  type = map(object({
    address = string
    macs    = list(string)
  }))
}

# The OVN subnet is routed to the OVN router's LAN address
variable "ovn" {
  type = object({
    subnet = string
    router = string
  })
}

variable "public_domain" {
  type = string
}

# Caddy's address, caddy_names resolve to it on the LAN
variable "caddy_address" {
  type = string
}

# Names of Caddy's sites on the public domain, the LAN gets Caddy's address for them
variable "caddy_names" {
  type    = list(string)
  default = []
}

# tessier's LAN address, for its static lease and eth.<public domain>
variable "tessier_address" {
  type = string
}
