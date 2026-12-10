variable "log_level" {
  type    = string
  default = "log"
}

variable "db_name" {
  type    = string
  default = "immich"
}

variable "smtp_sender" {
  type    = string
  default = null
}

variable "smtp_port" {
  type    = number
  default = 465
}

variable "smtp_secure" {
  type    = bool
  default = true # implicit ssltls, false means starttls
}

variable "secrets" {
  type = object({
    db_username             = optional(string, "postgres")
    db_password             = string
    smtp_host               = string
    smtp_username           = string
    smtp_password           = string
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

variable "storage_pool" {
  type = string
}

variable "storage_source" {
  type = string
}

variable "cache_pool" {
  type = string
}

variable "versions" {
  type = object({
    immich = string
    ml     = string
    db     = string
    cache  = string
  })
}

# Fixed OVN address and NIC per instance, see addresses.auto.tfvars
variable "addresses" {
  type = map(object({
    ipv4 = string
    nic  = map(string)
  }))
}
