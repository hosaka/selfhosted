output "probes" {
  value = [
    "https://metrics.${var.public_domain}/api/health",
  ]
}

output "backups" {
  value = {
    grafana = {
      volumes = {
        (incus_storage_volume.grafana_data.name) = {}
      }
    }
  }
}

output "ingress" {
  value = {
    name     = "metrics"
    vps_only = "${var.addresses.grafana.ipv4}:${local.grafana_ports.webui}"
    caddy    = <<-EOT
			metrics.${var.public_domain} {
				# no need to log requests to ourselves
				log {
					output discard
				}

				reverse_proxy ${var.addresses.grafana.ipv4}:${local.grafana_ports.webui}
			}
    EOT
  }
}

output "prometheus_address" {
  description = "Prometheus API on the mesh network, only reachable inside the cluster."
  value       = "${var.addresses.prometheus.ipv4}:${local.prometheus_ports.api}"
}

output "auth" {
  value = {
    groups = ["grafana_admin", "grafana_user"]

    clients = {
      grafana = {
        client_id                  = var.secrets.oidc_client_id
        client_secret              = sensitive(var.secrets.oidc_client_secret_hash)
        claims_policy              = "grafana"
        authorization_policy       = "two_factor"
        require_pkce               = true
        redirect_uris              = ["https://metrics.${var.public_domain}/login/generic_oauth"]
        scopes                     = ["openid", "email", "profile", "groups"]
        token_endpoint_auth_method = "client_secret_basic"
      }
    }

    claims_policies = {
      grafana = { id_token = ["email", "name", "groups", "preferred_username"] }
    }
  }
}
