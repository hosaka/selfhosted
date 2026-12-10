variable "secrets" {
  type = object({
    oidc_client_id          = string
    oidc_client_secret      = string
    oidc_client_secret_hash = string
  })
}

variable "public_domain" {
  type = string
}

variable "management_url" {
  type = string
}

# Cluster members that forward NetBird traffic to the LAN
variable "routing_peers" {
  type = set(string)
}

variable "caddy_address" {
  type = string
}

# LAN router with its prefix length, e.g. 10.10.0.1/24
variable "gateway" {
  type = string
}

# Names that VPN devices resolve through the LAN router
variable "match_domains" {
  type = list(string)
}
