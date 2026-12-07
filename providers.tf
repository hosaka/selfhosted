provider "incus" {
  accept_remote_certificate = true

  default_remote = var.cluster.name

  remote {
    name = var.cluster.name
  }

  remote {
    name     = "docker"
    address  = "https://docker.io"
    protocol = "oci"
    public   = true
  }

  remote {
    name     = "ghcr"
    address  = "https://ghcr.io"
    protocol = "oci"
    public   = true
  }

  remote {
    name     = "codeberg"
    address  = "https://codeberg.org"
    protocol = "oci"
    public   = true
  }
}

# Talks to LLDAP API, password managed via LDAP directly
provider "lldap" {
  http_url = "http://${module.auth.lldap_http_address}"
  ldap_url = "ldap://${module.auth.lldap_address}"
  password = var.secrets.auth.lldap_user_pass
  base_dn  = module.auth.lldap_base_dn
}

# Talks to NetBird API, with a service user token
provider "netbird" {
  management_url = "http://${module.netbird.api_address}"
  token          = var.secrets.netbird.api_token
}

# LuCI JSON-RPC over plain HTTP
provider "openwrt" {
  remote   = "http://${split("/", var.router.gateway)[0]}"
  user     = var.secrets.router.username
  password = var.secrets.router.password
}

provider "desec" {
  api_token = var.secrets.dns.desec_token
}
