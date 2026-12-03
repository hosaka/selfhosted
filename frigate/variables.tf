variable "camera1_host" {
  type = string
}

variable "camera2_host" {
  type = string
}

variable "secrets" {
  type = object({
    mqtt_user        = string
    mqtt_password    = string
    camera_user      = string
    camera1_password = string
    camera2_password = string
  })
}

variable "target" {
  type = string
}

variable "timezone" {
  type    = string
  default = "UTC"
}

variable "public_domain" {
  type = string
}

variable "private_domain" {
  type = string
}

variable "mqtt_host" {
  description = "Address of the MQTT broker, e.g. the mosquitto instance from the homeassistant module"
  type        = string
}

variable "storage_pool" {
  type = string
}

variable "storage_source" {
  type = string
}

variable "versions" {
  type = object({
    frigate = string
  })
}

# Fixed OVN address and NIC per instance, see addresses.auto.tfvars
variable "addresses" {
  type = map(object({
    ipv4 = string
    nic  = map(string)
  }))
}
