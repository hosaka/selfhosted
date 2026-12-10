# lldap
# defaults to "dc=<public_domain parts>", e.g. "dc=example,dc=com"
variable "lldap_base_dn" {
  type    = string
  default = null
}

# authelia
variable "smtp_sender" {
  type    = string
  default = null
}

variable "db_name" {
  type    = string
  default = "authelia"
}

variable "secrets" {
  type = object({
    # lldap
    lldap_user_pass  = string
    lldap_jwt_secret = string
    lldap_key_seed   = string
    lldap_password   = string

    # authelia
    session_secret         = string
    storage_encryption_key = string
    smtp_address           = string
    smtp_username          = string
    smtp_password          = string
    jwt_secret             = string
    db_username            = optional(string, "postgres")
    db_password            = string
  })
}

# Each service `auth` output. The OIDC clients, their policies and LDAP groups
variable "services" {
  type = any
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
    authelia = string
    lldap    = string
    db       = string
    cache    = string
  })
}

# Fixed OVN address and NIC per instance, see addresses.auto.tfvars
variable "addresses" {
  type = map(object({
    ipv4 = string
    nic  = map(string)
  }))
}
