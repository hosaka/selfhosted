variable "secrets" {
  type = object({
    api_key = string
    nzb_key = string
    servers = map(object({
      host        = string
      port        = optional(number, 563)
      username    = string
      password    = string
      connections = number
      priority    = number
      optional    = optional(bool, false)
      retention   = optional(number, 0)
    }))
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

variable "incomplete_pool" {
  type = string
}

variable "incomplete_source" {
  type = string
}

variable "versions" {
  type = object({
    sabnzbd = string
  })
}

# Fixed OVN address and NIC per instance, see addresses.auto.tfvars
variable "addresses" {
  type = map(object({
    ipv4 = string
    nic  = map(string)
  }))
}
