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

None of this has been tried on this cluster yet.

A node that dies shows up as `OFFLINE` in `incus cluster list`. Everything on the other nodes keeps running, and the `cluster` remote keeps working because the cluster name resolves to every node. tofu can't plan until the node is back or has left the cluster.

If it won't come back, remove it from the cluster:
```bash
incus cluster remove --force node-n
```

That deletes every instance Incus had on it. Volumes on the `linstor` pool have replicas on the other nodes and stay, anything on the node's `local` pool is gone and comes back from [backups](backups.md). The node's entries in the per-node pools and networks drop out of the tofu state on the next refresh. Don't apply a plan that destroys one of the `*_per_node` entries, the provider deletes the whole pool or network.

Then point every `target` in [main.tf](../main.tf) that names the node at another one and apply. The instances come back there with their `linstor` volumes attached. LINSTOR keeps listing the node and its replicas until it's told the node is lost:
```bash
incus exec linstor-controller -- linstor node lost node-n
```

### node-1

Three things on node-1 need more than a new `target`:

- `linstor-controller`: no `linstor` volume can attach anywhere until it runs again. Change `linstor_target`, apply only the controller with `tofu apply -target=module.linstor.incus_instance.linstor_controller`, restore it as in [Restores](backups.md#restores), then apply the rest.
- `nut`: move the UPS's USB cable to another node and point the `ups` module's `target` and `cluster_address` at it.
- `ovn-central-1`: OVN keeps running on `ovn-central-2` and `ovn-central-3`, which are still a majority. The first node in `ovn.central` creates the OVN databases (see [ovn/central.tf](../ovn/central.tf)), so a new `ovn-central-1` would start empty ones instead of joining the other two. Drop node-1 from `ovn.central` in [environment.auto.tfvars](../environment.auto.tfvars) instead, and remove its old member from both databases:
  ```bash
  incus exec ovn-central-2 -- ovs-appctl -t /var/run/ovn/ovnnb_db.ctl cluster/kick OVN_Northbound tcp:10.10.0.241:6643
  incus exec ovn-central-2 -- ovs-appctl -t /var/run/ovn/ovnsb_db.ctl cluster/kick OVN_Southbound tcp:10.10.0.241:6644
  ```
  Adding node-1 back to `ovn.central` needs a change in `ovn/central.tf` first, so that a new member joins the existing databases.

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
4. Join the cluster and answer the prompts with what the other nodes have, `incus storage show cluster:<pool> --target node-2` and `incus network show cluster:lan --target node-2` list it. Then go back to the cluster remote:
   ```bash
   incus cluster join cluster: node-n:
   incus remote switch cluster
   incus remote remove node-n
   ```
5. Run a plain `tofu apply`, it imports the node's entries in the per-node pools and networks. Not `just bootstrap server`, which turns the imports off.
6. The node is a LINSTOR satellite without a disk now. To give it one, do for it what `just bootstrap linstor` does: create the `nvme` pool and its `linstor` volume, then `linstor storage-pool create zfsthin node-n nvme nvme/linstor` on the controller.
