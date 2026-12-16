# Testing

> [!WARNING]
> This doc has been written by an LLM. Same goes for the test harness implementation itself.

A throwaway copy of the cluster runs on four IncusOS VMs on the host Incus daemon. Everything lives in an Incus project of its own called `selfhosted-test`, on a `testlan` bridge (10.20.0.1/24) and a `selfhosted-test` storage pool. The recipes are in [test/test.just](../test/test.just) and run as `just test <recipe>`.

The test cluster never runs from the checkout. Every recipe works in a staged copy of the repository in `test/out/root/`, made from the files git tracks or would track, with test addresses, dummy secrets and a local state on top. The production secrets, keys and state are never copied, so nothing a test run does can reach the real cluster.

## Requirements

- Incus with VM support (QEMU and UEFI firmware), swtpm, KVM and btrfs-progs, and a user that can reach the Incus daemon.
- Go installed, `mise install` can also provide it
- About 12G of free RAM, each node gets 3 gig, and 15G while the fifth node runs in the `add-node` scenario.

Check that everything is in place:
```bash
just test host
```

IncusOS enrolls its own Secure Boot keys, so the VMs need firmware with Secure Boot and no keys enrolled. An install that can't find Secure Boot will fail.

## Building the Test Cluster

```bash
just test up
```

This creates the VMs and their disks, installs IncusOS on node-1 to node-4, then runs `just bootstrap cluster`, `storage`, `server` and `linstor` in the staged copy, applies the infra modules and takes a snapshot named `bootstrapped`. It runs unattended and takes about 20 minutes the first time. Running it again picks up where it stopped and skips what's done, a complete cluster then takes about a minute to be brought up.

`test/out/` holds everything a test run writes: the VM config state, the staged copy, the test client certificate, the test state and its passphrase, and the snapshots' copies of them. `TEST_OUT` can be used to move it elsewhere. The IncusOS image is kept in `test/out/cache/`. A new environment takes the newest stable release, and every install after that builds its node's image from the same release, since `just bootstrap join` refuses a node whose Incus or LINSTOR differs from the cluster's.

node-5 is a spare: its VM and disks exist, stopped, and its directory is rendered into `test/out/spares/`, out of the cluster until the `add-node` scenario adds it.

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

See what that apply would change, extra arguments go to `tofu plan`:
```bash
just test plan
```

Make sure you run the `just test` recipes from the host and not from inside the test shell.

Each refresh of the staged copy replaces it with the checkout again, except for the test values on top: `environment.auto.tfvars`, the dummy `secrets.auto.tfvars` and keys, the node directories, the client and update config, and the local backend. The harness renders each node's directory whole, production's never come along. They are links into `test/out/overlay/`, so an edit made to them in the test shell survives the next refresh. Dropping node-1 from `ovn.central` in the shell, for example, persists until a restore.

Install IncusOS on a node again. It restores the VM's `empty` snapshot, taken before its first boot, so the VM keeps its other snapshots:
```bash
just test install node-2
```

Lose a node for good, as a machine that died: its VM stops and its marker in `test/out/installed/` goes, so `wait` and `restore` leave it alone until it's installed again:
```bash
just test lose node-2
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

Both stop every VM first. A restore refuses when a VM or disk lacks the snapshot, which happens when a change to the VM config replaced it since. A restore leaves a VM that wasn't installed when the snapshot was taken, a lost node or the spare, as it is and stopped.

To free the memory while the test cluster isn't needed, stop every VM, along with any tofu providers a killed test run left behind. `start` brings the installed VMs back as they were and waits until the cluster is ready:
```bash
just test stop
just test start
```

Each member hands its cluster database role to another on its way down, and with every member stopping at once some of those handovers fail. Once, after a `stop` that came right after a `start`, the next `start` waited with "the cluster doesn't answer" for good: node-1 had come up as a stand-by before the others agreed on a leader, and never looked for one again. Find the member that doesn't answer and restart its Incus:
```bash
incus exec --project selfhosted-test local:node-1 -- incus cluster list
incus exec --project selfhosted-test local:node-1 -- systemctl restart incus
```

## Scenarios

The rehearsals of [maintenance.md](maintenance.md), scripted in [test/scenario.just](../test/scenario.just). Each starts from a snapshot, runs the runbook's steps unattended and checks the outcome, and stops at the first check that fails, leaving the test cluster as it was for a look. A probe container with a `linstor` volume stands in for an app: its marker file has to survive, and it has to reach the test LAN's gateway through OVN wherever it runs.

```bash
just test scenario lose-node node-1
```

| Scenario | What it rehearses |
|---|---|
| `lose-node <node>` | the node dies, `just bootstrap remove` takes it out, its OVN central and the LINSTOR controller move, the controller comes back from an export, the apply brings the probe back elsewhere. Kept as the snapshot `<node>-lost`. |
| `rebuild-node <node>` | from `<node>-lost`: the node is reinstalled, `just bootstrap join` refuses its boot drive and stops when nobody answers, then joins over the certificate a failed join left trusted, and the apply imports its pools and networks. |
| `add-node` | node-5 gets its directory, is installed and joins, the probe moves onto it. |
| `all` | `lose-node node-1`, `rebuild-node node-1`, `lose-node node-4` and `add-node`, then back to `bootstrapped`. About 25 minutes. |

The config edits a runbook step asks for are made in the test environment's copy: overlay files like `environment.auto.tfvars` in `test/out/overlay/`, and tracked files like `main.tf` as sed scripts in `test/out/edits/`, which every refresh of the staged copy replays onto the checkout's version. A line of a script that no longer changes anything stops the refresh. Snapshots keep both.

## Tearing Down

Delete the VMs, their disks, the bridge, the pool, the project and everything in `test/out/` except the cached IncusOS image:
```bash
just test down
```

To delete the cached image as well, and with it everything the harness keeps outside git:
```bash
just test clean
```
