variable "db_name" {
  type    = string
  default = "paperless"
}

variable "secrets" {
  type = object({
    secret_key              = string
    admin_user              = optional(string, "admin")
    admin_password          = string
    db_username             = optional(string, "postgres")
    db_password             = string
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

variable "timezone" {
  type    = string
  default = "UTC"
}

variable "public_domain" {
  type = string
}

variable "versions" {
  type = object({
    paperless = string
    db        = string
    cache     = string
  })
}

# Fixed OVN address and NIC per instance, see addresses.auto.tfvars
variable "addresses" {
  type = map(object({
    ipv4 = string
    nic  = map(string)
  }))
}
