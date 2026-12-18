locals {
  forgejo_ports = {
    webui = 3000
    ssh   = 2222
    db    = 5432
  }

  forgejo_goaway_ports = {
    proxy = 8080
  }

  forgejo_url = "http://${var.addresses.forgejo.ipv4}:${local.forgejo_ports.webui}"
  signing_key = "/var/lib/gitea/signing/id_ed25519"
}

resource "incus_instance" "forgejo_goaway" {
  name = "forgejo-goaway"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:weebdatahoarder/go-away:${var.versions.go_away}"

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.forgejo_goaway.nic
  }

  file {
    content            = templatefile("${path.module}/go-away.yml.tftpl", { forgejo_url = local.forgejo_url })
    target_path        = "/policy.yml"
    mode               = "0600"
    create_directories = true
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "oci.entrypoint" = "/bin/sh -c 'while [ ! -f /policy.yml ]; do sleep 1; done; exec /docker-entrypoint.sh'"

    "environment.GOAWAY_BACKEND"            = "code.${var.public_domain}=${local.forgejo_url}"
    "environment.GOAWAY_CHALLENGE_TEMPLATE" = "forgejo"
    "environment.GOAWAY_CLIENT_IP_HEADER"   = "X-Real-Ip"
  }

  depends_on = [incus_instance.forgejo]
}

resource "null_resource" "forgejo_goaway_restart" {
  triggers = {
    config = sha1(jsonencode(incus_instance.forgejo_goaway.config))
    files  = sha1(jsonencode([for f in incus_instance.forgejo_goaway.file : [f.target_path, f.content]]))
  }

  provisioner "local-exec" {
    command = "incus restart ${incus_instance.forgejo_goaway.name}"
  }
}

resource "incus_storage_volume" "forgejo_data" {
  name = "forgejo-data"
  pool = "linstor"

  config = merge({
    "size"        = "64GiB"
    "initial.uid" = "1000"
    "initial.gid" = "1000"
  }, var.snapshots)
}

resource "incus_instance" "forgejo" {
  name = "forgejo"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "codeberg:forgejo/forgejo:${var.versions.forgejo}-rootless"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/var/lib/gitea"
      pool   = incus_storage_volume.forgejo_data.pool
      source = incus_storage_volume.forgejo_data.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.forgejo.nic
  }

  file {
    content = templatefile("${path.module}/app.ini.tftpl", {
      public_domain = var.public_domain
      http_port     = local.forgejo_ports.webui
      ssh_port      = local.forgejo_ports.ssh

      db_name         = var.db_name
      db_username     = var.secrets.db_username
      db_password     = sensitive(var.secrets.db_password)
      db_host         = var.addresses.forgejo_database.ipv4
      smtp_address    = var.secrets.smtp_address
      smtp_port       = var.smtp_port
      mailer_from     = coalesce(var.mailer_from, "Code <code@${var.public_domain}>")
      mailer_user     = sensitive(var.secrets.mailer_user)
      mailer_password = sensitive(var.secrets.mailer_password)
      internal_token  = sensitive(var.secrets.internal_token)
      trusted_proxies = join(",", var.trusted_proxies)
      secret_key      = sensitive(var.secrets.secret_key)
      lfs_jwt_secret  = sensitive(var.secrets.lfs_jwt_secret)
      signing_key     = "${local.signing_key}.pub"
    })

    target_path        = "/var/lib/gitea/custom/conf/app.ini"
    uid                = 1000
    gid                = 1000
    mode               = "0600"
    create_directories = true
  }

  file {
    content            = file("${path.module}/templates/custom/extra_links.tmpl")
    target_path        = "/var/lib/gitea/custom/templates/custom/extra_links.tmpl"
    uid                = 1000
    gid                = 1000
    mode               = "0600"
    create_directories = true
  }

  file {
    content            = file("${path.module}/templates/package/content/generic.tmpl")
    target_path        = "/var/lib/gitea/custom/templates/package/content/generic.tmpl"
    uid                = 1000
    gid                = 1000
    mode               = "0600"
    create_directories = true
  }

  file {
    content            = sensitive(file("${path.module}/signing.key"))
    target_path        = local.signing_key
    uid                = 1000
    gid                = 1000
    mode               = "0600"
    create_directories = true
  }

  file {
    content            = file("${path.module}/signing.key.pub")
    target_path        = "${local.signing_key}.pub"
    uid                = 1000
    gid                = 1000
    mode               = "0644"
    create_directories = true
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.USER_UID" = "1000"
    "environment.USER_GID" = "1000"
    "environment.TZ"       = var.timezone
  }

  exec = {
    "10-add-oauth" = {
      command = ["/bin/sh", "-c", <<-EOT
        forgejo admin auth add-oauth \
          --provider=openidConnect --name=Authelia \
          --key="$KEY" --secret="$SECRET" --auto-discover-url="$DISCOVERY" \
          --scopes=openid --scopes=email --scopes=profile --scopes=groups \
          --group-claim-name=groups --admin-group=forgejo_admin \
          --required-claim-name=groups --required-claim-value=forgejo_user --skip-local-2fa || true
      EOT
      ]
      environment = {
        KEY       = var.secrets.oidc_client_id
        SECRET    = sensitive(var.secrets.oidc_client_secret)
        DISCOVERY = "https://auth.${var.public_domain}/.well-known/openid-configuration"
      }
      uid = 1000
      gid = 1000
    }
  }

  depends_on = [incus_instance.forgejo_database]
}

resource "null_resource" "forgejo_restart" {
  triggers = {
    config = nonsensitive(sha1(jsonencode(incus_instance.forgejo.config)))
    files  = nonsensitive(sha1(jsonencode([for f in incus_instance.forgejo.file : [f.target_path, f.content]])))
  }

  provisioner "local-exec" {
    command = "incus restart ${incus_instance.forgejo.name}"
  }
}

resource "incus_storage_volume" "forgejo_db" {
  name = "forgejo-db"
  pool = "linstor"

  config = merge({
    # postgres user in alpine
    "initial.uid" = "70"
    "initial.gid" = "70"
  }, var.snapshots)
}

resource "incus_instance" "forgejo_database" {
  name = "forgejo-database"
  type = "container"

  target   = var.target
  profiles = ["default", "oci", "datastore"]
  image    = "docker:postgres:${var.versions.db}"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/var/lib/postgresql"
      pool   = incus_storage_volume.forgejo_db.pool
      source = incus_storage_volume.forgejo_db.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.forgejo_database.nic
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.POSTGRES_DB"       = var.db_name
    "environment.POSTGRES_USER"     = var.secrets.db_username
    "environment.POSTGRES_PASSWORD" = sensitive(var.secrets.db_password)
    "environment.PGTZ"              = var.timezone
  }
}

output "probes" {
  value = [
    "https://${var.public_domain}/public.pgp",
    "https://code.${var.public_domain}/api/healthz",
  ]
}

output "backups" {
  value = {
    forgejo = {
      volumes = {
        (incus_storage_volume.forgejo_data.name) = {
          excludes    = ["repo-archive"]
          excludes_s3 = ["packages", "git/repositories/github", "git/repositories/codeberg"]
        }
        (incus_storage_volume.forgejo_db.name) = {}
      }
      databases = [incus_instance.forgejo_database.name]
    }
  }
}

output "forgejo_address" {
  description = "Forgejo's address inside the cluster"
  value       = local.forgejo_url
}

output "ingress" {
  value = {
    name       = "code"
    public     = ["code.${var.public_domain}"]
    caddy_apex = <<-EOT
			handle_path /sh/dotinstall {
				reverse_proxy ${var.addresses.forgejo.ipv4}:${local.forgejo_ports.webui}
				rewrite * /hosaka/.dotfiles/raw/branch/main/.local/bin/dotinstall
			}
			handle_path /public.pgp {
				reverse_proxy ${var.addresses.forgejo.ipv4}:${local.forgejo_ports.webui}
				rewrite * /hosaka.gpg
			}
			handle_path /void/* {
				reverse_proxy ${var.addresses.forgejo.ipv4}:${local.forgejo_ports.webui}
				rewrite * /api/packages/hosaka/generic/vast-packages/{path}
			}
			handle /virga* {
				@goget query go-get=1
				handle @goget {
					header Content-Type "text/html; charset=utf-8"
					respond `<html><head><meta name="go-import" content="${var.public_domain}/virga git https://code.${var.public_domain}/hosaka/virga.git"></head></html>` 200
				}
				handle {
					redir https://code.${var.public_domain}/hosaka/virga 302
				}
			}
    EOT
    caddy      = <<-EOT
			code.${var.public_domain} {
				reverse_proxy ${var.addresses.forgejo_goaway.ipv4}:${local.forgejo_goaway_ports.proxy} {
					header_up X-Real-IP {remote_host}
				}
			}
    EOT
    frpc       = <<-EOT
      [[proxies]]
      name = "ssh-code"
      type = "tcpmux"
      multiplexer = "httpconnect"
      customDomains = ["git.${var.public_domain}"]
      localIP = "${var.addresses.forgejo.ipv4}"
      localPort = ${local.forgejo_ports.ssh}
    EOT
  }
}

output "auth" {
  value = {
    groups = ["forgejo_admin", "forgejo_user"]

    clients = {
      forgejo = {
        client_id                  = var.secrets.oidc_client_id
        client_secret              = sensitive(var.secrets.oidc_client_secret_hash)
        authorization_policy       = "two_factor"
        require_pkce               = true
        redirect_uris              = ["https://code.${var.public_domain}/user/oauth2/Authelia/callback"]
        scopes                     = ["openid", "email", "profile", "groups"]
        token_endpoint_auth_method = "client_secret_basic"
      }
    }
  }
}
