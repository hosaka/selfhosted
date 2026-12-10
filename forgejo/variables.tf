variable "db_name" {
  type    = string
  default = "forgejo"
}

variable "smtp_port" {
  type    = number
  default = 465
}

variable "mailer_from" {
  type    = string
  default = null
}

variable "trusted_proxies" {
  type    = list(string)
  default = ["127.0.0.0/8", "::1/128", "10.0.0.0/8"]
}

variable "secrets" {
  type = object({
    smtp_address            = string
    db_username             = optional(string, "postgres")
    db_password             = string
    mailer_user             = string
    mailer_password         = string
    internal_token          = string
    secret_key              = string
    lfs_jwt_secret          = string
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
    go_away = string
    forgejo = string
    db      = string
  })
}

# Fixed OVN address and NIC per instance, see addresses.auto.tfvars
variable "addresses" {
  type = map(object({
    ipv4 = string
    nic  = map(string)
  }))
}
