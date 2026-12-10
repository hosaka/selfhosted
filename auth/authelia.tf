locals {
  authelia_ports = {
    api     = 9091
    metrics = 9959
    db      = 5432
    valkey  = 6379
  }

  authelia_globals = {
    public_domain = var.public_domain

    db_address             = var.addresses.authelia_database.ipv4
    db_name                = var.db_name
    db_password            = sensitive(var.secrets.db_password)
    db_username            = var.secrets.db_username
    jwt_secret             = sensitive(var.secrets.jwt_secret)
    jwks_key               = sensitive(indent(10, trimspace(file("${path.module}/private.pem"))))
    lldap_address          = var.addresses.lldap.ipv4
    lldap_port             = local.lldap_ports.ldap
    lldap_base_dn          = local.lldap_base_dn
    lldap_password         = sensitive(var.secrets.lldap_password)
    session_secret         = sensitive(var.secrets.session_secret)
    smtp_address           = var.secrets.smtp_address
    smtp_password          = sensitive(var.secrets.smtp_password)
    smtp_sender            = coalesce(var.smtp_sender, "Authelia <auth@${var.public_domain}>")
    smtp_username          = sensitive(var.secrets.smtp_username)
    valkey_address         = var.addresses.authelia_valkey.ipv4
    valkey_port            = local.authelia_ports.valkey
    storage_encryption_key = sensitive(var.secrets.storage_encryption_key)
    metrics_port           = local.authelia_ports.metrics
  }

  oidc_names = {
    for section in ["clients", "claims_policies", "scopes", "authorization_policies", "user_attributes", "lifespans"] :
    section => flatten([for s in var.services : keys(try(s[section], {}))])
  }
  duplicate_oidc_names = distinct(flatten([
    for section, names in local.oidc_names : [for i, name in names : "${section}.${name}" if index(names, name) != i]
  ]))

  oidc_client_missing_fields = merge([
    for s in var.services : {
      for name, client in try(s.clients, {}) : name => [
        for field in concat(
          ["client_id", "authorization_policy", "token_endpoint_auth_method", "require_pkce", "redirect_uris", "scopes"],
          try(client.public, false) ? [] : ["client_secret"],
        ) : field if !can(client[field])
      ]
    }
  ]...)
  incomplete_oidc_clients = [
    for name, fields in local.oidc_client_missing_fields : "${name} needs ${join(", ", fields)}" if length(fields) > 0
  ]

  oidc_clients = merge([for s in var.services : try(s.clients, {})]...)

  oidc = {
    claims_policies        = merge([for s in var.services : try(s.claims_policies, {})]...)
    scopes                 = merge([for s in var.services : try(s.scopes, {})]...)
    authorization_policies = merge([for s in var.services : try(s.authorization_policies, {})]...)
    lifespans              = { custom = merge([for s in var.services : try(s.lifespans, {})]...) }

    clients = [
      for name, client in local.oidc_clients : merge(
        {
          client_name                      = name
          public                           = false
          response_types                   = ["code"]
          grant_types                      = ["authorization_code"]
          access_token_signed_response_alg = "none"
          userinfo_signed_response_alg     = "none"
        },
        { for k, v in { consent_mode = "implicit" } : k => v if !try(client.public, false) },
        { for k, v in { pkce_challenge_method = "S256" } : k => v if try(client.require_pkce, false) },
        client,
      )
    ]
  }

  authelia_config = sensitive(templatefile("${path.module}/authelia.yml.tftpl", merge(local.authelia_globals, {
    oidc            = local.oidc
    user_attributes = merge([for s in var.services : try(s.user_attributes, {})]...)
    cors_origins    = flatten([for s in var.services : try(s.cors_origins, [])])
  })))
}

resource "incus_instance" "authelia" {
  name = "authelia"
  type = "container"

  target   = var.target
  profiles = ["default", "oci"]
  image    = "ghcr:authelia/authelia:${var.versions.authelia}"

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.authelia.nic
  }

  file {
    content            = local.authelia_config
    target_path        = "/config/configuration.yml"
    mode               = "0600"
    create_directories = true
  }

  wait_for {
    type = "ipv4"
  }

  config = {
    "oci.entrypoint" = "/bin/sh -c 'while [ ! -f /config/configuration.yml ]; do sleep 1; done; exec /app/entrypoint.sh'"
  }

  lifecycle {
    precondition {
      condition     = length(local.duplicate_oidc_names) == 0
      error_message = "more than one service defines ${join(", ", local.duplicate_oidc_names)}"
    }
    precondition {
      condition     = length(local.incomplete_oidc_clients) == 0
      error_message = "incomplete OIDC clients: ${join("; ", local.incomplete_oidc_clients)}"
    }
  }

  depends_on = [incus_instance.authelia_database, incus_instance.authelia_valkey, incus_instance.lldap]
}

resource "incus_storage_volume" "authelia_db" {
  name = "authelia-db"
  pool = "linstor"

  config = merge({
    # postgres user in alpine
    "initial.uid" = "70"
    "initial.gid" = "70"
  }, var.snapshots)
}

resource "incus_instance" "authelia_database" {
  name = "authelia-database"
  type = "container"

  target   = var.target
  profiles = ["default", "oci", "datastore"]
  image    = "docker:postgres:${var.versions.db}"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/var/lib/postgresql"
      pool   = incus_storage_volume.authelia_db.pool
      source = incus_storage_volume.authelia_db.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.authelia_database.nic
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

resource "incus_storage_volume" "authelia_cache" {
  name = "authelia-cache"
  pool = "linstor"

  config = {
    # valkey user in alpine
    "initial.uid" = "999"
    "initial.gid" = "1000"
  }
}

resource "incus_instance" "authelia_valkey" {
  name = "authelia-valkey"
  type = "container"

  target   = var.target
  profiles = ["default", "oci", "datastore"]
  image    = "docker:valkey/valkey:${var.versions.cache}"

  device {
    name = "data"
    type = "disk"
    properties = {
      path   = "/data"
      pool   = incus_storage_volume.authelia_cache.pool
      source = incus_storage_volume.authelia_cache.name
    }
  }

  device {
    name       = "eth0"
    type       = "nic"
    properties = var.addresses.authelia_valkey.nic
  }

  wait_for {
    type = "ipv4"
  }
}

resource "null_resource" "authelia_restart" {
  triggers = {
    config = nonsensitive(sha1(local.authelia_config))
  }

  provisioner "local-exec" {
    command = "incus exec authelia -- authelia validate-config --config /config/configuration.yml && incus restart authelia"
  }

  depends_on = [incus_instance.authelia]
}
