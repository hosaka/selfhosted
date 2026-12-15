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

This has been rehearsed in the [test harness](testing.md), losing node-1, rebuilding it and then losing node-4, but not on the cluster itself.

A node that dies shows up as `OFFLINE` in `incus cluster list`. Everything on the other nodes keeps running, and the `cluster` remote keeps working because it lists every node. tofu can't plan until the node is back or has left the cluster.

If it won't come back, remove it from the cluster and from the `cluster` remote's URLs:
```bash
incus cluster remove --force node-n
just bootstrap remote
```

That deletes every instance Incus had on it. Volumes on the `linstor` pool have replicas on the other nodes and stay, anything on the node's own pools (`local`, and `nas` and `ssd` on node-4) is gone and comes back from [backups](backups.md).

The tofu state still holds the node's entries in the per-node resources. Refreshing some of them fails now that the member is gone, and the ones with a destroy step would run it against the missing member. Drop them all from the state instead of letting tofu destroy them, for a `*_per_node` pool or network the provider would delete the whole pool or network:
```bash
tofu state list | grep -F '["node-n"]' | xargs -d '\n' tofu state rm
```

Then point everything that names the node at another one: every `target` in [main.tf](../main.tf), and for node-4 the volumes in [storage_volumes.tf](../storage_volumes.tf). Every node is an OVN chassis and three of them run the OVN central database, see [OVN](#ovn) for both. Apply, and the instances come back on their new nodes with their `linstor` volumes attached. LINSTOR keeps listing the node and its replicas until it's told the node is lost:
```bash
incus exec linstor-controller -- linstor node lost node-n
```

The `linstor` volumes run on the replicas left until the node is rebuilt, see [Rebuilding a Node](#rebuilding-a-node).

### OVN

OVN keeps a lost node's chassis registered with the node's address, and a rebuilt node can't register its own at the same address until it's gone. Find it by its hostname and delete it:
```bash
incus exec ovn-central-2 -- ovn-sbctl --no-leader-only --columns=name,hostname list Chassis
incus exec ovn-central-2 -- ovn-sbctl --no-leader-only chassis-del <name>
```

The OVN router's LAN side runs on one node and moves to another on its own when that node is lost, every node is a candidate.

The OVN central database runs on three nodes and needs two of them to agree. A lost node's central moves to the node that has none, node-4 today, and keeps its address. For node-1, in [environment.auto.tfvars](../environment.auto.tfvars):
```hcl
  central = {
    node-2 = "10.10.0.242"
    node-3 = "10.10.0.243"
    node-4 = "10.10.0.241"
  }
```

Before applying, remove the lost central from both databases through one of the others:
```bash
incus exec ovn-central-2 -- ovs-appctl -t /var/run/ovn/ovnnb_db.ctl cluster/kick OVN_Northbound tcp:10.10.0.241:6643
incus exec ovn-central-2 -- ovs-appctl -t /var/run/ovn/ovnsb_db.ctl cluster/kick OVN_Southbound tcp:10.10.0.241:6644
```

The apply creates the new central, which joins the existing databases through one of the other members (see [ovn/central.tf](../ovn/central.tf)). The addresses stay the same, so the chassis and the node seeds don't change. A rebuilt node doesn't get its central back, it's the spare from then on.

### node-1

Two things on node-1 need more than a new `target`:

- `linstor-controller`: no `linstor` volume can attach anywhere until it runs again. Change `linstor_target`, apply only the controller with `tofu apply -target=module.linstor.incus_instance.linstor_controller`, restore it as in [Restores](backups.md#restores), then apply the rest. The controller depends on the OVN network through the default profile, so that first apply makes the [OVN](#ovn) changes too. Edit the config for them before it.
- `nut`: move the UPS's USB cable to another node and point the `ups` module's `target` and `cluster_address` at it.

### Rebuilding a Node

A rebuilt node keeps its name and address, they come from its seed in `incus/node-n/`.

1. Build its image with `just bootstrap image node-n` and install it as in [Setup](../README.md#setup).
2. Add it as a temporary remote, enable its `linstor` service (set `.config.enabled` to `true` in the editor) and point it at the controller:
   ```bash
   incus remote add node-n <node address>
   incus remote switch node-n
   incus admin os service edit linstor
   incus config set storage.linstor.controller_connection http://<linstor-controller address>:3370
   ```
3. Register it as a satellite on the controller:
   ```bash
   incus exec cluster:linstor-controller -- linstor node create node-n <node address> --node-type satellite
   ```
4. Join the cluster. Give `node-n` as the member name, the prompt offers the node's full domain name, which LINSTOR doesn't know as a satellite. Answer the other prompts with what the other nodes have, `incus storage show cluster:<pool> --target node-2` and `incus network show cluster:lan --target node-2` list it. Then go back to the cluster remote:
   ```bash
   incus cluster join cluster: node-n:
   incus remote switch cluster
   incus remote remove node-n
   ```
   A join that fails leaves the node's certificate trusted under the name it tried, which makes the next attempt fail too. Find it with `incus config trust list cluster:` and remove it with `incus config trust remove cluster:<fingerprint>` first.
5. Run a plain `tofu apply`, it imports the node's entries in the per-node pools and networks. Not `just bootstrap server`, which turns the imports off.
6. The node is a LINSTOR satellite without a disk now. To give it one, do for it what `just bootstrap linstor` does: wipe the drive, `zpool create` refuses it while it still carries the old `nvme` pool, create the `nvme` pool and its `linstor` volume, then `linstor storage-pool create zfsthin node-n nvme nvme/linstor` on the controller. Then bring the `linstor` volumes back to three replicas:
   ```bash
   incus exec linstor-controller -- linstor resource-group adjust linstor
   ```
