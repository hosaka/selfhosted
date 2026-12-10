locals {
  immich_ports = {
    webui            = 2283
    api_metrics      = 8081
    jobs_metrics     = 8082
    machine_learning = 3003
    db               = 5432
    valkey           = 6379
  }

  # see: https://github.com/immich-app/immich/blob/main/docs/docs/install/config-file.md
  immich_config = sensitive(jsonencode({
    server = {
      externalDomain = "https://immich.${var.public_domain}"
    }
    oauth = {
      enabled                 = true
      autoRegister            = true
      issuerUrl               = "https://auth.${var.public_domain}/.well-known/openid-configuration"
      clientId                = var.secrets.oidc_client_id
      clientSecret            = var.secrets.oidc_client_secret
      scope                   = "openid email profile immich"
      buttonText              = "Login with Authelia"
      profileSigningAlgorithm = "RS256"
    }
    passwordLogin = {
      enabled = false
    }
    ffmpeg = {
      accel = "qsv"
    }
    storageTemplate = {
      enabled = true
    }
    backup = {
      database = {
        enabled = false
      }
    }
    newVersionCheck = {
      enabled = false
    }
    notifications = {
      smtp = {
        enabled = true
        from    = coalesce(var.smtp_sender, "Immich <immich@${var.public_domain}>")
        transport = {
          host     = var.secrets.smtp_host
          port     = var.smtp_port
          secure   = var.smtp_secure
          username = var.secrets.smtp_username
          password = var.secrets.smtp_password
        }
      }
    }
  }))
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

  file {
    content            = local.immich_config
    target_path        = "/config/immich.json"
    mode               = "0600"
    create_directories = true
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "oci.entrypoint" = "tini -- /bin/bash -c 'while [ ! -f /config/immich.json ]; do sleep 1; done; exec start.sh'"

    "environment.IMMICH_CONFIG_FILE" = "/config/immich.json"
    "environment.IMMICH_ENV"         = "production"
    "environment.IMMICH_LOG_LEVEL"   = var.log_level
    "environment.IMMICH_LOG_FORMAT"  = "json"
    # can be removed when https://github.com/immich-app/immich/pull/33480 is released
    "environment.IMMICH_HOST"                       = "0.0.0.0"
    "environment.IMMICH_TELEMETRY_INCLUDE"          = "all"
    "environment.IMMICH_API_METRICS_PORT"           = local.immich_ports.api_metrics
    "environment.IMMICH_MICROSERVICES_METRICS_PORT" = local.immich_ports.jobs_metrics
    "environment.DB_HOSTNAME"                       = var.addresses.immich_database.ipv4
    "environment.DB_USERNAME"                       = var.secrets.db_username
    "environment.DB_PASSWORD"                       = sensitive(var.secrets.db_password)
    "environment.DB_DATABASE_NAME"                  = var.db_name
    "environment.REDIS_HOSTNAME"                    = var.addresses.immich_valkey.ipv4
    "environment.IMMICH_MACHINE_LEARNING_URL"       = "http://${var.addresses.immich_machine_learning.ipv4}:${local.immich_ports.machine_learning}"
    "environment.TZ"                                = var.timezone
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
    config        = nonsensitive(sha1(jsonencode(incus_instance.immich.config)))
    immich_config = nonsensitive(sha1(local.immich_config))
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
