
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

variable "timezone" {
  type    = string
  default = "UTC"
}

variable "public_domain" {
  type = string
}

variable "private_domain" {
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
    # site names reachable from the internet, the rest only answer on the LAN
    public = optional(list(string), [])
    # how LAN clients reach the site names: "local" resolves them to Caddy,
    # "frp" keeps the public records, for names that carry more than HTTP through frp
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
