variable "target" {
  type = string
}

variable "bootstrap" {
  description = "Registers the satellites and starts the controller, only for a brand-new cluster."
  type        = bool
  default     = false
}

variable "members" {
  type = map(any)
}

variable "member_config" {
  description = "Each member's config of the linstor pool."
  type        = map(map(string))
}

variable "controller_version" {
  description = "LINSTOR version the controller installs instead of the newest, the satellites' own. Only for a brand-new cluster."
  type        = string
  default     = null
}

variable "timezone" {
  type    = string
  default = "UTC"
}

