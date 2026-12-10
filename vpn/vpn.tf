data "netbird_user" "opentofu" {
  name = "opentofu"
}

data "netbird_token" "provider" {
  user_id = data.netbird_user.opentofu.id
  name    = "provider"
}

check "api_token_expiry" {
  assert {
    condition     = timecmp(data.netbird_token.provider.expiration_date, timeadd(plantimestamp(), "720h")) > 0
    error_message = "The NetBird API token expires on ${data.netbird_token.provider.expiration_date}, create a new one for the opentofu service user and replace netbird.api_token."
  }
}

resource "netbird_account_settings" "this" {
  user_approval_required = false
}

resource "netbird_group" "routers" {
  name = "routers"
}

resource "netbird_setup_key" "routers" {
  for_each = var.routing_peers

  name           = each.key
  type           = "one-off"
  auto_groups    = [netbird_group.routers.id]
  expiry_seconds = 86400
}

resource "null_resource" "routing_peer" {
  for_each = var.routing_peers

  triggers = {
    target = each.key
    config = jsonencode({
      config = {
        enabled               = true
        management_url        = "${var.management_url}:443"
        setup_key             = netbird_setup_key.routers[each.key].key
        disable_client_routes = true
        disable_dns           = true
      }
    })
  }

  provisioner "local-exec" {
    command = <<-EOT
      out=$(incus query -X PUT --data "$CONFIG" '/os/1.0/services/netbird?target=${self.triggers.target}' 2>&1) || {
        echo "$out" | sed "s/$SETUP_KEY/<setup key>/g"
        exit 1
      }
    EOT
    environment = {
      CONFIG    = self.triggers.config
      SETUP_KEY = netbird_setup_key.routers[each.key].key
    }
  }

  provisioner "local-exec" {
    when    = destroy
    command = "incus query -X PUT --data '{\"config\": {\"enabled\": false}}' '/os/1.0/services/netbird?target=${self.triggers.target}'"
  }
}

output "auth" {
  value = {
    groups = ["netbird_user"]

    clients = {
      netbird = {
        client_id                  = var.secrets.oidc_client_id
        client_secret              = sensitive(var.secrets.oidc_client_secret_hash)
        claims_policy              = "netbird"
        authorization_policy       = "netbird"
        require_pkce               = false
        redirect_uris              = ["https://vpn.${var.public_domain}/oauth2/callback"]
        scopes                     = ["openid", "email", "profile"]
        token_endpoint_auth_method = "client_secret_basic"
      }
    }

    claims_policies = {
      netbird = { id_token = ["email", "email_verified", "name", "preferred_username"] }
    }

    authorization_policies = {
      netbird = {
        default_policy = "deny"
        rules = [{
          policy  = "two_factor"
          subject = ["group:netbird_user"]
        }]
      }
    }
  }
}
