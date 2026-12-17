locals {
  alloy_ports = {
    api    = 12345
    syslog = 1514
  }


  alloy_configs = {
    for node in var.log_collectors :
    node => templatefile("${path.module}/alloy.alloy.tftpl", {
      node          = node
      loki_url      = "http://${var.addresses.loki.ipv4}:${local.loki_ports.api}/loki/api/v1/push"
      syslog_port   = local.alloy_ports.syslog
      syslog_sender = local.syslog_senders[node]
      ansi          = "(?:\\\\x1b\\\\[[0-9;]*m)*"
    })
  }

  # the member whose Alloy receives each member's journal, the next one in name order
  syslog_receivers = {
    for i, node in sort(var.log_collectors) :
    node => sort(var.log_collectors)[(i + 1) % length(var.log_collectors)]
  }

  syslog_senders = { for sender, receiver in local.syslog_receivers : receiver => sender }
}

# Each member runs an Alloy that tails the console output LXC writes for every
# instance into the logs directory, which is mounted read only.
resource "incus_instance" "alloy" {
  for_each = var.log_collectors

  name = "alloy-${each.key}"
  type = "container"

  target   = each.key
  profiles = ["default", "oci"]
  image    = "docker:grafana/alloy:v${var.versions.alloy}"

  device {
    name = "logs"
    type = "disk"
    properties = {
      path     = "/logs"
      source   = "/var/lib/incus/logs"
      shift    = "true"
      readonly = "true"
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses["alloy-${each.key}"].nic
  }

  file {
    content            = local.alloy_configs[each.key]
    target_path        = "/etc/alloy/cluster.alloy"
    mode               = "0644"
    create_directories = true
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    # files are pushed after the instance starts
    "oci.entrypoint" = "/bin/sh -c 'while [ ! -f /etc/alloy/cluster.alloy ]; do sleep 1; done; exec /bin/alloy run /etc/alloy/cluster.alloy --storage.path=/var/lib/alloy/data --server.http.listen-addr=0.0.0.0:${local.alloy_ports.api} --disable-reporting'"
  }
}

# alloy keeps its read positions in its storage path, so a restart picks up where it left off
resource "null_resource" "alloy_restart" {
  for_each = var.log_collectors

  triggers = {
    config       = sha1(jsonencode(incus_instance.alloy[each.key].config))
    alloy_config = sha1(local.alloy_configs[each.key])
  }

  provisioner "local-exec" {
    command = "incus restart ${incus_instance.alloy[each.key].name}"
  }
}

# IncusOS forwards each member's journal to the Alloy on the next member, so a member's boot gets logged too:
# netlogd re-sends the journal as soon as the network is up, while the member's own Alloy only starts with
# its instances, and UDP drops whatever has no listener. Members reboot one at a time, so the receiving one
# is up, and its Alloy labels the lines with the member that sends them, not with its own.
# The provider has no resource for this IncusOS API.
# UDP because the systemd-netlogd in IncusOS doesn't have rfc5425 nor separates messages over TCP.
resource "null_resource" "host_syslog" {
  for_each = var.log_collectors

  triggers = {
    target = each.key
    config = jsonencode({
      config = {
        syslog = {
          address    = "${var.addresses["alloy-${local.syslog_receivers[each.key]}"].ipv4}:${local.alloy_ports.syslog}"
          protocol   = "udp"
          log_format = "rfc5424"
        }
      }
    })
  }

  provisioner "local-exec" {
    command = "incus query -X PUT --data '${self.triggers.config}' '/os/1.0/system/logging?target=${self.triggers.target}'"
  }

  provisioner "local-exec" {
    when    = destroy
    command = "incus query -X PUT --data '{\"config\": {}}' '/os/1.0/system/logging?target=${self.triggers.target}'"
  }
}
