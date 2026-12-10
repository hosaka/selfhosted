resource "lldap_group" "apps" {
  for_each     = var.groups
  display_name = each.key
}

# LLDAP's built-in groups only have numeric ids
data "lldap_groups" "all" {}

locals {
  # by name, the app groups ids are known once they're created
  groups = merge(
    { for g in data.lldap_groups.all.groups : g.display_name => g.id },
    { for name, g in lldap_group.apps : name => g.id },
  )
}
