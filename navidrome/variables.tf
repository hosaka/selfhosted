variable "secrets" {
  type = object({
    oidc_client_id          = string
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
    navidrome          = string
    oidc_plugin        = string
    oidc_plugin_sha256 = string
  })
}

# Fixed OVN address and NIC per instance, see addresses.auto.tfvars
variable "addresses" {
  type = map(object({
    ipv4 = string
    nic  = map(string)
  }))
}
