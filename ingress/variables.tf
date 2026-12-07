
variable "secrets" {
  type = object({
    frp_server_addr           = string
    frp_auth_token            = string
    frps_dashboard_secret_key = string
    acme_email                = string
  })
}

# For the DNS challenge, only allowed to write the `_acme-challenge` records
variable "desec_token" {
  type      = string
  sensitive = true
}

variable "target" {
  type = string
}

variable "snapshots" {
  type    = map(string)
  default = {}
}

# LAN addresses NetBird traffic arrives from
variable "routing_peers" {
  type    = list(string)
  default = []
}

variable "timezone" {
  type    = string
  default = "UTC"
}

variable "public_domain" {
  type = string
}

variable "versions" {
  type = object({
    frpc  = string
    caddy = string
  })
}

variable "services" {
  type = list(object({
    name       = string
    caddy      = optional(string, "")
    caddy_apex = optional(string, "")
    frpc       = optional(string, "")
    # site names reachable from the internet
    public = optional(list(string), [])
    # host:port that only the VPS reaches through an stcp proxy
    vps_only = optional(string, "")
    # how LAN clients reach the site names:
    # - "local" resolves them to Caddy
    # - "frp" keeps the public records (todo: should be called public instead)
    resolve_via = optional(string, "local")
  }))
  default = []

  validation {
    condition     = alltrue([for s in var.services : contains(["local", "frp"], s.resolve_via)])
    error_message = "resolve_via must be \"local\" or \"frp\"."
  }
}

# Fixed OVN address and NIC per instance, see addresses.auto.tfvars
variable "addresses" {
  type = map(object({
    ipv4 = string
    nic  = map(string)
  }))
}
