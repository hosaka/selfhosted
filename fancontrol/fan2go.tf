locals {
  fan2go_ports = {
    api     = 9001
    metrics = 9000
  }

  fan2go_config = yamlencode({
    dbPath = "/var/lib/fan2go/fan2go.db"

    sensors = [{ id = "cpu", hwmon = { platform = "k10temp", index = 1 } }]

    curves = [{ id = "cpu", linear = { sensor = "cpu", steps = { "50" = "0%", "65" = "40%", "80" = "100%" } } }]

    # the controller has no pwm_enable to hand control back, so leave the fans at full speed whenever fan2go stops.
    # neverStop alone lets a fan stall at its measured minimum, because fan2go's stall check waits for an RPM average
    # of exactly 0 that never comes, so the floor is set well above it.
    fans = [for channel in var.controller.channels : {
      id                = "arctic-${channel}"
      hwmon             = { platform = "arctic_fan", rpmChannel = channel, pwmChannel = channel }
      curve             = "cpu"
      neverStop         = true
      minPwm            = 51
      startPwm          = 51
      pwmMap            = "identity"
      setPwmToGetPwmMap = "identity"
      controlMode       = { onExit = { speed = 255 } }
    }]

    api = {
      enabled = true
      host    = "0.0.0.0"
      port    = local.fan2go_ports.api
    }

    statistics = {
      enabled = true
      host    = "0.0.0.0"
      port    = local.fan2go_ports.metrics
    }
  })
}

resource "incus_storage_volume" "fan2go_data" {
  name   = "fan2go-data"
  pool   = "local"
  target = var.target
}

resource "incus_instance" "fan2go" {
  name = "fan2go"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:hosaka/fan2go-novidia:${var.versions.fan2go}"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/var/lib/fan2go"
      pool   = incus_storage_volume.fan2go_data.pool
      source = incus_storage_volume.fan2go_data.name
    }
  }

  device {
    name = "controller"
    type = "disk"
    properties = {
      source = var.controller.sysfs
      path   = var.controller.sysfs
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.fan2go.nic
  }

  file {
    content            = local.fan2go_config
    target_path        = "/etc/fan2go/fan2go.yaml"
    mode               = "0644"
    create_directories = true
  }

  wait_for {
    type = "ipv4"
  }

  # The pwm files are owned by host, so this has to be a privileged container.
  # Privileged containers get /sys read-only and AppArmor profile denies writes under /sys/devices unless nesting is on
  config = {
    "security.privileged" = "true"
    "security.nesting"    = "true"
    "oci.entrypoint"      = "/bin/sh -c 'while [ ! -f /etc/fan2go/fan2go.yaml ]; do sleep 1; done; exec /usr/bin/fan2go --no-style'"
  }
}

resource "null_resource" "fan2go_restart" {
  triggers = {
    config = sha1(local.fan2go_config)
  }

  provisioner "local-exec" {
    command = "incus restart ${incus_instance.fan2go.name}"
  }
}
