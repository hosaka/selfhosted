variable "secrets" {
  type = object({
    oidc_client_id = string
    # unused for now, the SSO plugin keeps its own copy in /config
    # but let's hope that Jellyfin gets native OIDC support one day
    oidc_client_secret      = string
    oidc_client_secret_hash = string
  })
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

variable "media_pool" {
  type = string
}

variable "media_source" {
  type = string
}

variable "versions" {
  type = object({
    jellyfin = string
  })
}

# Fixed OVN address and NIC per instance, see addresses.auto.tfvars
variable "addresses" {
  type = map(object({
    ipv4 = string
    nic  = map(string)
  }))
}
