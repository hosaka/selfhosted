variable "target" {
  type = string
}

variable "controller" {
  description = "The fan controller's USB device in sysfs and the PWM channels with a fan connected"
  type = object({
    sysfs    = string
    channels = list(number)
  })

  validation {
    condition     = startswith(var.controller.sysfs, "/sys/devices/")
    error_message = "The controller must be a real device path under /sys/devices, not a /sys/class or /sys/bus link."
  }
}

variable "versions" {
  type = object({
    fan2go = string
  })
}

# Fixed OVN address and NIC per instance, see addresses.auto.tfvars
variable "addresses" {
  type = map(object({
    ipv4 = string
    nic  = map(string)
  }))
}
