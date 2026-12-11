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

variable "timezone" {
  type    = string
  default = "UTC"
}

