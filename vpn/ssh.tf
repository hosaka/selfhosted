resource "netbird_policy" "ssh" {
  name        = "ssh"
  description = "Peers can reach each other over sshd"

  rule {
    name          = "ssh"
    protocol      = "tcp"
    ports         = ["22"]
    sources       = [data.netbird_group.all.id]
    destinations  = [data.netbird_group.all.id]
    bidirectional = false
  }
}
