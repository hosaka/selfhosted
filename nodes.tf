locals {
  node_seeds = {
    for seed in fileset(path.root, "incus/node-*/network.yml") : basename(dirname(seed)) => {
      network = yamldecode(file("${path.root}/${seed}"))
      install = yamldecode(file("${path.root}/${dirname(seed)}/install.yml"))
      node    = yamldecode(file("${path.root}/${dirname(seed)}/node.yml"))
    }
  }

  node_uplinks = {
    for name, seed in local.node_seeds : name => one([
      for link in concat(try(seed.network.bonds, []), try(seed.network.interfaces, [])) : link
      if contains(try(link.roles, []), "cluster")
    ])
  }

  # every node with a directory in incus/, members or not, also read by incus/bootstrap.just
  nodes = {
    for name, seed in local.node_seeds : name => {
      name          = name
      address       = split("/", [for address in local.node_uplinks[name].addresses : address if can(cidrnetmask(address))][0])[0]
      uplink        = local.node_uplinks[name].name
      macs          = concat([local.node_uplinks[name].hwaddr], try(seed.node.macs, []))
      boot_drive    = "/dev/disk/by-id/${seed.install.target.id}"
      linstor_drive = try(seed.node.linstor_drive, null)
      zpools        = try(seed.node.zpools, [])
      sources       = seed.node.sources
      drives = compact(concat(
        ["/dev/disk/by-id/${seed.install.target.id}"],
        [try(seed.node.linstor_drive, null)],
        sort(flatten(try(seed.node.zpools[*].devices, []))),
      ))
    }
  }
}
