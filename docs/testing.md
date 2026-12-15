# Testing

> [!WARNING]
> This doc has been written by an LLM. Same goes for the test harness implementation itself.

A throwaway copy of the cluster runs on four IncusOS VMs on the host Incus daemon. Everything lives in an Incus project of its own called `selfhosted-test`, on a `testlan` bridge (10.20.0.1/24) and a `selfhosted-test` storage pool. The recipes are in [test/test.just](../test/test.just) and run as `just test <recipe>`.

The test cluster never runs from the checkout. Every recipe works in a staged copy of the repository in `test/out/root/`, made from the files git tracks or would track, with test addresses, dummy secrets and a local state on top. The production secrets, keys and state are never copied, so nothing a test run does can reach the real cluster.

## Requirements

- Incus with VM support (QEMU and UEFI firmware), swtpm, KVM and btrfs-progs, and a user that can reach the Incus daemon.
- Go installed, `mise install` can also provide it
- About 20G of free RAM, each node gets 5 gig.

Check that everything is in place:
```bash
just test host
```

IncusOS enrolls its own Secure Boot keys, so the VMs need firmware with Secure Boot and no keys enrolled. An install that can't find Secure Boot will fail.

## Building the Test Cluster

```bash
just test up
```

This creates the VMs and their disks, installs IncusOS on each, then runs `just bootstrap cluster`, `storage`, `server` and `linstor` in the staged copy, applies the infra modules and takes a snapshot named `bootstrapped`. It runs unattended and takes about 20 minutes the first time. Running it again picks up where it stopped and skips what's done, a complete cluster then takes about a minute to be brought up.

`test/out/` holds everything a test run writes: the VM config state, the staged copy, the test client certificate, the test state and its passphrase, and the snapshots' copies of them. `TEST_OUT` can be used to move it elsewhere. The newest stable IncusOS image is kept in `test/out/cache/`, and every install builds its node's image from that copy, so a new IncusOS release is the only thing downloaded again.

## Working With It

Open a shell in the staged copy, where `incus`, `tofu` and `just` talk to the test cluster instead of the real one:
```bash
just test shell
```

The test client lists every node's address for the cluster, as `just bootstrap remote` sets it in production too, and tries the one that last worked first, so it keeps reaching the cluster with any node down.

Run a single command:
```bash
just test run incus cluster list
```

Apply a change from the checkout to the test cluster, the staged copy is refreshed first:
```bash
just test apply
```

Make sure you run the `just test` recipes from the host and not from inside the test shell.

Each refresh of the staged copy replaces it with the checkout again, except for the test values on top: `environment.auto.tfvars`, the dummy `secrets.auto.tfvars` and keys, the node directories, the client and update config, and the local backend. The harness renders each node's directory whole, production's never come along. They are links into `test/out/overlay/`, so an edit made to them in the test shell survives the next refresh. Dropping node-1 from `ovn.central` in the shell, for example, persists until a restore.

Install IncusOS on a node again, which replaces its VM and deletes the VM's snapshots:
```bash
just test install node-2
```

Wait until every node is online:
```bash
just test wait
```

## Snapshots

Snapshot every VM and its disks under a name, with the test state, the overlay and the client config next to them:
```bash
just test snapshot <name>
```

To go back to a snapshot taken previously:
```bash
just test restore bootstrapped
```

Both stop every VM first. A restore refuses when a VM or disk lacks the snapshot, which happens when an install or a change to the VM config replaced it since.

A node lost for good in a rehearsal is stopped and its marker in `test/out/installed/` deleted, like `incus cluster remove` takes it out of the cluster. A restore leaves a VM that wasn't installed when the snapshot was taken as it is and stopped, so rebuilding a lost node with `just test install` keeps the snapshots taken while it was gone usable.

## Tearing Down

Delete the VMs, their disks, the bridge, the pool, the project and everything in `test/out/` except the cached IncusOS image:
```bash
just test down
```

To delete the cached image as well, and with it everything the harness keeps outside git:
```bash
just test clean
```
