output "metrics_address" {
  description = "fan2go's Prometheus metrics, only reachable inside the cluster"
  value       = "${var.addresses.fan2go.ipv4}:${local.fan2go_ports.metrics}"
}
