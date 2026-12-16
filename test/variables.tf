# Absolute path of TEST_OUT, the rendered files go to its rendered/ directory.
variable "out" {
  type = string

  validation {
    condition     = startswith(var.out, "/")
    error_message = "out must be an absolute path."
  }
}

# PEM of the test client certificate, which the nodes trust from their seed.
variable "client_certificate" {
  type = string
}

# Sparse loop file holding every VM disk, it only takes what the VMs write.
variable "pool_size" {
  type    = string
  default = "200GiB"
}

# IncusOS enrolls its own keys, so it needs firmware with Secure Boot but without keys. Incus picks
# that for false where the host has a Secure Boot build as its generic firmware, like Debian. Where
# the generic one has no Secure Boot, like on Void, true gives the Secure Boot build, keyless there.
variable "secureboot" {
  type    = bool
  default = false
}

variable "cpus" {
  type    = number
  default = 2
}

# A bootstrapped node used 1.2 to 1.8 GiB with 5 GiB, node-1 the most with the LINSTOR controller.
variable "memory" {
  type    = string
  default = "3GiB"
}
