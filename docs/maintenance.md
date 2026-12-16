# Maintenance

## Updating

IncusOS downloads updates in the background and applies them on the next reboot. Because the Linstor controller only accepts satellites that match it's version exactly, the `incus-linstor` application has it's version pinned. An update either keeps the Linstor version and then performs a rolling reboot of the cluster members, or it brings a newer version, then the controller is upgraded first (after a snapshot) and each satellite comes back online when a member reboots. The steps are the same either way. See [incus/os.just](../incus/os.just) for details on how this all works.

> [!WARNING]
> It is a very good idea to make sure the OS updates are performed outside of automated backup schedule.
> See [docs/backups.md](backups.md) for backup schedules and more info.

See what versions are being used, what's staged and the newest IncusOS release with its Linstor version:
```bash
just os
```

Download the newest IncusOS and Linstor to every member. Nothing is restarted or applied at this stage:
```bash
just os stage
```

Reboot the members one by one:
```bash
just os update
```

Before each reboot the script waits until every Linstor replica is in sync and checks the DRBD device sizes against their volumes. If it interrupted half-way, running `just os update` again carries on with the members that still need a reboot. But it's definitely worth investigating if the update process get's stuck on a step for too long or outputs something that sounds like trouble.

### Failures and Recovery

1. Upgrading `linstor-controller` fails or keeps showing errors:

   `just os update` keeps waiting for the controller to run the new Linstor version. No member has rebooted at this point, so stop the update and restore the controller's old package and database from the snapshot taken before the upgrade:
   ```bash
   incus snapshot restore linstor-controller linstor-<old version>
   ```

   The satellites still run the old version and reconnect, `just os synced` confirms it. Don't update until a fixed Linstor release is out, then `just os stage` and `just os update` as usual. Once a member has rebooted onto the new satellite version, restoring the snapshot no longer helps.

## Power Off/On

Powering the members off one by one leaves Linstor out of sync because the apps keep writing until the last replica is gone. Instead, the shutdown stops every app while all the members are still up, waits until every Linstor replica is in sync and no volume is in use and only then powers off all the members. After power-on only the cluster infra services start by themselves (Linstor, OVN, NUT), the apps themselves need to be started with `just os start`. See [incus/os.just](../incus/os.just) for details.

Stop the apps and power off every member:
```bash
just os shutdown
```

Once the maintenance is done, power every machine back on in any order, then start the apps:
```bash
just os start
```

It waits until every member is online, the Linstor satellites are connected, the cluster's own services run and every replica is in sync, so a long wait usually means a member didn't come back. When the UPS powers the cluster off, the apps aren't stopped first, so they start by themselves once the power is back and `just os start` only starts whatever autostart left behind.

### Failures and Recovery
If the shutdown itself stops half-way after the apps are stopped, running `just os start` will bring them back up.

## Losing a Node

> [!WARNING]
> This section has been written by an LLM.

This has been rehearsed in the [test harness](testing.md), losing node-1 and rebuilding it and losing node-4, and the `lose-node`, `rebuild-node` and `add-node` [scenarios](testing.md#scenarios) repeat it, but not on the cluster itself.

A node that dies shows up as `OFFLINE` in `incus cluster list`. Everything on the other nodes keeps running, and the `cluster` remote keeps working because it lists every node. tofu can't plan until the node is back or has left the cluster.

If it won't come back, remove it:
```bash
just bootstrap remove node-n
```

It asks first, then takes the node out of the cluster and the `cluster` remote's URLs, drops its entries from the tofu state, removes its OVN central from the OVN databases and its OVN chassis, and tells LINSTOR the node is lost. Running it again does whatever is left. It refuses a node that still answers at its address, one that came back or was reinstalled, because its OVN chassis and LINSTOR satellite are in use again.

Leaving the cluster deletes every instance Incus had on the node. Volumes on the `linstor` pool have replicas on the other nodes and stay, anything on the node's own pools (`local`, and `nas` and `ssd` on node-4) is gone and comes back from [backups](backups.md). The node's entries in the per-node resources leave the tofu state instead of being destroyed: refreshing some of them fails without the member, the ones with a destroy step would run it against the missing member, and destroying a `*_per_node` pool or network would delete the whole pool or network.

Then point everything that names the node at another one: every `target` in [main.tf](../main.tf), and for node-4 the volumes in [storage_volumes.tf](../storage_volumes.tf). `remove` lists those lines when it's done. If it ran an OVN central, move it as in [OVN](#ovn). Apply, and the instances come back on their new nodes with their `linstor` volumes attached. The `linstor` volumes run on the replicas left until the node is rebuilt, see [Rebuilding a Node](#rebuilding-a-node).

### OVN

Every node is an OVN chassis. The OVN router's LAN side runs on one node and moves to another on its own when that node is lost, every node is a candidate. A lost node's chassis stays registered with the node's address, and a rebuilt node can't register its own until it's gone, so `just bootstrap remove` deletes it.

The OVN central database runs on three nodes and needs two of them to agree. `just bootstrap remove` removes a lost node's central from both databases through one of the others, at the address `ovn.central` gives it. The central then moves to the node that has none, node-4 today, and keeps its address. Move it only after `just bootstrap remove` ran. Moved before, `remove` can no longer tell which raft server was the node's, and prints the kick commands for every server no running central has instead. For node-1, in [environment.auto.tfvars](../environment.auto.tfvars):
```hcl
  central = {
    node-2 = "10.10.0.242"
    node-3 = "10.10.0.243"
    node-4 = "10.10.0.241"
  }
```

The apply creates the new central, which joins the existing databases through one of the other members (see [ovn/central.tf](../ovn/central.tf)). The addresses stay the same, so the chassis and the node seeds don't change. A rebuilt node doesn't get its central back, it's the spare from then on.

### node-1

Two things on node-1 need more than a new `target`:

- `linstor-controller`: no `linstor` volume can attach anywhere until it runs again, and `just bootstrap remove` can't tell LINSTOR the node is lost before that. Change `linstor_target`, apply only the controller with `tofu apply -target=module.linstor.incus_instance.linstor_controller`, restore it as in [Restores](backups.md#restores), run `just bootstrap remove node-1` again, then apply the rest. The controller depends on the OVN network through the default profile, so that first apply makes the [OVN](#ovn) changes too. Edit the config for them before it.
- `nut`: move the UPS's USB cable to another node and point the `ups` module's `target` and `cluster_address` at it.

### Rebuilding a Node

A rebuilt node keeps its name and address, they come from its directory in `incus/node-n/`.

1. Build its image with `just bootstrap image node-n` and install it as in [Setup](../README.md#setup).
2. Join it to the cluster:
   ```bash
   just bootstrap join node-n
   ```
   This registers it as a LINSTOR satellite, joins it with the pool and network answers from the tofu config, gives it its `nvme` drive in LINSTOR if it's one of the nodes that have one (it asks before wiping the drive), brings the `linstor` volumes back to three replicas and adds the node to the `cluster` remote. A join that failed halfway leaves the node's certificate trusted, the recipe removes it, so running it again is fine.
3. Run a plain `tofu apply`, it imports the node's entries in the per-node pools and networks. Not `just bootstrap server`, which turns the imports off.

A fresh install runs the newest stable IncusOS, and Incus and LINSTOR only join members of the same version. When the cluster is behind, the join stops before changing anything and says so. Roll the cluster forward first as in [Updating](#updating), the members reboot one at a time while the `linstor` volumes have two replicas.

node-4's `nas` and `ssd` pools sit on its own drives. After a reinstall IncusOS doesn't import them, and the join stops until they exist on the node again.
