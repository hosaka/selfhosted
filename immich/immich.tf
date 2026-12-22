locals {
  immich_ports = {
    webui            = 2283
    api_metrics      = 8081
    jobs_metrics     = 8082
    machine_learning = 3003
    db               = 5432
    valkey           = 6379
  }
}

resource "incus_storage_volume" "immich_thumbs" {
  name   = "immich-thumbs"
  pool   = var.cache_pool
  target = var.target

  config = {
    # since this is mounted inside /data volume, it also has to be `shifted`
    "security.shifted" = "true"
  }
}

resource "incus_storage_volume" "immich_encoded_video" {
  name   = "immich-encoded-video"
  pool   = var.cache_pool
  target = var.target

  config = {
    # since this is mounted inside /data volume, it also has to be `shifted`
    "security.shifted" = "true"
  }
}

resource "incus_storage_volume" "immich_server_cache" {
  name   = "immich-server-cache"
  pool   = var.cache_pool
  target = var.target
}

resource "incus_instance" "immich" {
  name = "immich"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:immich-app/immich-server:v${var.versions.immich}"

  device {
    name = "storage"
    type = "disk"
    properties = {
      path   = "/data"
      pool   = var.storage_pool
      source = var.storage_source
    }
  }

  device {
    name = "thumbs"
    type = "disk"
    properties = {
      path   = "/data/thumbs"
      pool   = incus_storage_volume.immich_thumbs.pool
      source = incus_storage_volume.immich_thumbs.name
    }
  }

  device {
    name = "encoded-video"
    type = "disk"
    properties = {
      path   = "/data/encoded-video"
      pool   = incus_storage_volume.immich_encoded_video.pool
      source = incus_storage_volume.immich_encoded_video.name
    }
  }

  device {
    name = "cache"
    type = "disk"
    properties = {
      path   = "/cache"
      pool   = incus_storage_volume.immich_server_cache.pool
      source = incus_storage_volume.immich_server_cache.name
    }
  }

  # hardware transcoding
  device {
    name = "gpu"
    type = "gpu"
    properties = {
      gputype  = "physical"
      vendorid = "8086" # Intel Arc A310 Eco
      # vendorid = "1002" # iGPU on amdgpu driver
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.immich.nic
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.IMMICH_ENV"                        = "production"
    "environment.IMMICH_LOG_FORMAT"                 = "json"
    "environment.IMMICH_TELEMETRY_INCLUDE"          = "all"
    "environment.IMMICH_API_METRICS_PORT"           = local.immich_ports.api_metrics
    "environment.IMMICH_MICROSERVICES_METRICS_PORT" = local.immich_ports.jobs_metrics
    "environment.DB_HOSTNAME"                       = var.addresses.immich_database.ipv4
    "environment.DB_USERNAME"                       = var.secrets.db_username
    "environment.DB_PASSWORD"                       = sensitive(var.secrets.db_password)
    "environment.DB_DATABASE_NAME"                  = var.db_name
    "environment.REDIS_HOSTNAME"                    = var.addresses.immich_valkey.ipv4
    "environment.TZ"                                = var.timezone

    # see: https://docs.immich.app/install/environment-variables#system-config
    "environment.IMMICH_CONFIG_SERVER_EXTERNAL_DOMAIN"           = "https://immich.${var.public_domain}"
    "environment.IMMICH_CONFIG_LOGGING_LEVEL"                    = var.log_level
    "environment.IMMICH_CONFIG_MACHINE_LEARNING_URLS"            = "http://${var.addresses.immich_machine_learning.ipv4}:${local.immich_ports.machine_learning}"
    "environment.IMMICH_CONFIG_MACHINE_LEARNING_CLIP_MODEL_NAME" = "ViT-B-16-SigLIP2__webli"
    "environment.IMMICH_CONFIG_STORAGE_TEMPLATE_ENABLED"         = true
    "environment.IMMICH_CONFIG_BACKUP_DATABASE_ENABLED"          = false
    "environment.IMMICH_CONFIG_NEW_VERSION_CHECK_ENABLED"        = false
    "environment.IMMICH_CONFIG_FFMPEG_ACCEL"                     = "qsv"
    # hardware decoding rotates portrait videos, can be removed when https://github.com/immich-app/immich/issues/33996 is fixed in the shipped ffmpeg
    "environment.IMMICH_CONFIG_FFMPEG_ACCEL_DECODE" = false

    "environment.IMMICH_CONFIG_PASSWORD_LOGIN_ENABLED"          = false
    "environment.IMMICH_CONFIG_PASSKEY_ENABLED"                 = false
    "environment.IMMICH_CONFIG_OAUTH_ENABLED"                   = true
    "environment.IMMICH_CONFIG_OAUTH_AUTO_REGISTER"             = true
    "environment.IMMICH_CONFIG_OAUTH_ISSUER_URL"                = "https://auth.${var.public_domain}/.well-known/openid-configuration"
    "environment.IMMICH_CONFIG_OAUTH_CLIENT_ID"                 = var.secrets.oidc_client_id
    "environment.IMMICH_CONFIG_OAUTH_CLIENT_SECRET"             = sensitive(var.secrets.oidc_client_secret)
    "environment.IMMICH_CONFIG_OAUTH_SCOPE"                     = "openid email profile immich"
    "environment.IMMICH_CONFIG_OAUTH_BUTTON_TEXT"               = "Login with Authelia"
    "environment.IMMICH_CONFIG_OAUTH_PROFILE_SIGNING_ALGORITHM" = "RS256"

    "environment.IMMICH_CONFIG_NOTIFICATIONS_SMTP_ENABLED"            = true
    "environment.IMMICH_CONFIG_NOTIFICATIONS_SMTP_FROM"               = coalesce(var.smtp_sender, "Immich <immich@${var.public_domain}>")
    "environment.IMMICH_CONFIG_NOTIFICATIONS_SMTP_TRANSPORT_HOST"     = sensitive(var.secrets.smtp_host)
    "environment.IMMICH_CONFIG_NOTIFICATIONS_SMTP_TRANSPORT_PORT"     = var.smtp_port
    "environment.IMMICH_CONFIG_NOTIFICATIONS_SMTP_TRANSPORT_SECURE"   = var.smtp_secure
    "environment.IMMICH_CONFIG_NOTIFICATIONS_SMTP_TRANSPORT_USERNAME" = sensitive(var.secrets.smtp_username)
    "environment.IMMICH_CONFIG_NOTIFICATIONS_SMTP_TRANSPORT_PASSWORD" = sensitive(var.secrets.smtp_password)
  }

  depends_on = [incus_instance.immich_database, incus_instance.immich_valkey, incus_instance.immich_machine_learning]
}

resource "incus_storage_volume" "immich_model_cache" {
  name   = "immich-model-cache"
  pool   = var.cache_pool
  target = var.target
}

resource "incus_instance" "immich_machine_learning" {
  name = "immich-machine-learning"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:immich-app/immich-machine-learning:v${var.versions.ml}"

  device {
    name = "cache"
    type = "disk"
    properties = {
      path   = "/cache"
      pool   = incus_storage_volume.immich_model_cache.pool
      source = incus_storage_volume.immich_model_cache.name
    }
  }

  # hardware accelerated
  device {
    name = "gpu"
    type = "gpu"
    properties = {
      gputype  = "physical"
      vendorid = "8086" # Intel Arc A310 Eco
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.immich_machine_learning.nic
  }

  wait_for {
    type = "ipv4"
  }
}

resource "incus_storage_volume" "immich_db" {
  name = "immich-db"
  pool = "linstor"

  config = merge({
    # postgres user in debian
    "initial.uid" = "999"
    "initial.gid" = "999"
  }, var.snapshots)
}

resource "incus_instance" "immich_database" {
  name = "immich-database"
  type = "container"

  target   = var.target
  profiles = ["default", "oci", "datastore"]
  image    = "ghcr:immich-app/postgres:${var.versions.db}"

  # mounted one level above PGDATA so initdb gets an empty directory
  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/var/lib/postgresql"
      pool   = incus_storage_volume.immich_db.pool
      source = incus_storage_volume.immich_db.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.immich_database.nic
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "environment.POSTGRES_DB"          = var.db_name
    "environment.POSTGRES_USER"        = var.secrets.db_username
    "environment.POSTGRES_PASSWORD"    = sensitive(var.secrets.db_password)
    "environment.POSTGRES_INITDB_ARGS" = "--data-checksums"
    "environment.PGTZ"                 = var.timezone
  }
}

resource "incus_storage_volume" "immich_cache" {
  name = "immich-cache"
  pool = "linstor"

  config = {
    # valkey user in alpine
    "initial.uid" = "999"
    "initial.gid" = "1000"
  }
}

resource "incus_instance" "immich_valkey" {
  name = "immich-valkey"
  type = "container"

  target   = var.target
  profiles = ["default", "oci", "datastore"]
  image    = "docker:valkey/valkey:${var.versions.cache}"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/data"
      pool   = incus_storage_volume.immich_cache.pool
      source = incus_storage_volume.immich_cache.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.immich_valkey.nic
  }

  wait_for {
    type = "ipv4"
  }
}

resource "null_resource" "immich_restart" {
  triggers = {
    config = nonsensitive(sha1(jsonencode(incus_instance.immich.config)))
  }

  provisioner "local-exec" {
    command = "incus restart ${incus_instance.immich.name}"
  }
}

output "probes" {
  value = [
    "https://immich.${var.public_domain}/api/server/ping",
  ]
}

output "backups" {
  value = {
    immich = {
      volumes = {
        (incus_storage_volume.immich_db.name) = {}
      }
      databases = [incus_instance.immich_database.name]
    }
  }
}

output "ingress" {
  value = {
    name   = "immich"
    public = ["immich.${var.public_domain}"]
    caddy  = <<-EOT
			immich.${var.public_domain} {
				reverse_proxy ${var.addresses.immich.ipv4}:${local.immich_ports.webui}
			}
    EOT
  }
}

output "metrics_addresses" {
  description = "Prometheus metrics of the api and the job worker, only reachable inside the cluster"
  value = {
    api  = "${var.addresses.immich.ipv4}:${local.immich_ports.api_metrics}"
    jobs = "${var.addresses.immich.ipv4}:${local.immich_ports.jobs_metrics}"
  }
}

output "auth" {
  value = {
    groups = ["immich_admin", "immich_user"]

    clients = {
      immich = {
        client_id            = var.secrets.oidc_client_id
        client_secret        = sensitive(var.secrets.oidc_client_secret_hash)
        claims_policy        = "immich"
        authorization_policy = "immich"
        require_pkce         = true
        redirect_uris = [
          "https://immich.${var.public_domain}/auth/login",
          "https://immich.${var.public_domain}/user-settings",
          "app.immich:///oauth-callback",
        ]
        scopes                       = ["openid", "email", "profile", "immich"]
        userinfo_signed_response_alg = "RS256"
        token_endpoint_auth_method   = "client_secret_post"
      }
    }

    claims_policies = {
      immich = {
        custom_claims = {
          immich_role = { attribute = "immich_role" }
        }
      }
    }

    scopes = {
      immich = { claims = ["immich_role"] }
    }

    authorization_policies = {
      immich = {
        default_policy = "deny"
        rules = [{
          policy  = "one_factor"
          subject = ["group:immich_admin", "group:immich_user"]
        }]
      }
    }

    user_attributes = {
      immich_role = { expression = "\"immich_admin\" in groups ? \"admin\" : \"user\"" }
    }
  }
}
