# Running OCI SSH Bastion on a NixOS (oci-image) instance with Oracle Cloud Agent

This document describes how to bring Oracle Cloud Agent (OCA) onto NixOS as a
`modules/cloud/` module in `nixos-base` (https://github.com/impure0xntk/nixos-base),
so that OCI Bastion **managed SSH sessions** work against a NixOS target.

Building on the earlier research (`t_bce31b9d`, `t_d2e68482`, `t_f7964db3`),
this covers the required Oracle Cloud Agent integration in addition to the
previously documented port-forwarding approach.

## 0. Prerequisites

- A NixOS instance is running on OCI (for example, a qcow2 GPT+ESP image built from nixpkgs `virtualisation/oci-image.nix`).
- The instance has no public IP; SSH access goes through Bastion only.
- The OCI CLI is available on the client (`~/.oci/config`).
- Replace every `[...]` placeholder with a value from your own environment.

```bash
export COMPARTMENT_OCID=ocid1.compartment.oc1..aaa...
export TARGET_VCN_OCID=ocid1.vcn.oc1..aaa...
export TARGET_SUBNET_OCID=ocid1.subnet.oc1..aaa...
export TARGET_INSTANCE_OCID=ocid1.instance.oc1..aaa...
export TARGET_PRIVATE_IP=10.x.x.x
export TARGET_USER=alice                 # the user created on the NixOS side (not Oracle Linux's opc)
export CLIENT_CIDR=203.0.113.0/24        # your global IP
export KEY=$HOME/.ssh/id_ed25519         # client key pair for Bastion
export SESSION_TTL=3600                  # 1800-10800 seconds
```

## 1. Why Oracle Cloud Agent is required

OCI Bastion managed SSH sessions require all of the following on the target
instance (per Oracle's official Bastion Overview / Create Managed SSH Session docs):

1. A Linux platform image
2. A running OpenSSH server
3. **A running Oracle Cloud Agent**
4. **The Bastion plugin enabled and running**

The nixpkgs NixOS OCI image module (`oci-common.nix`) only enables `sshd`; it does
not ship Oracle Cloud Agent. nixpkgs 25.11 has neither an `oracle-cloud-agent`
package nor a NixOS module. That is why `modules/cloud/` adds the agent to NixOS.

> Note: **Port-forwarding sessions** work with `sshd` alone, without the agent
> (see `oci-bastion-setup.sh` in `t_f7964db3`). The agent in this module is needed
> only if you want managed SSH (automatic session key injection).

## 2. Additional module for nixos-base (`modules/cloud/oci/`)

This is a new `cloud` category, picked up automatically by
`nixosModules.mySystemModules`. Setting `my.system.cloud.oci.enable` to `true`
enables the following.

- `modules/cloud/oci/oracle-cloud-agent.nix`: a package that unpacks Oracle's official
  `oracle-cloud-agent` snap (UPL-1.0, statically linked Go binary, x86_64 + aarch64)
  from its squashfs, producing a derivation that runs without snapd. The snap ID,
  revision, and checksum are the same artifacts used by void-oci's packaging
  (https://github.com/brdelphus/void-oci); they were downloaded directly and their
  `sha256sum` verified against upstream for both architectures.
- `modules/cloud/oci/default.nix`: agent-only wiring — runs the service and
  generates `/etc/oracle-cloud-agent/agent.yml` (plugin execution paths point to a
  writable mirror at `/var/lib/oracle-cloud-agent/plugins`, because the Nix store is
  read-only while the agent itself grants file capabilities to the plugin binaries),
  and mirrors plugin configs from the package into `/etc/oracle-cloud-agent/plugins/<p>/config.yml`.
- `modules/cloud/oci/bastion.nix`: everything Bastion-specific, inert unless
  `my.system.cloud.oci.bastion.enable` is true. It implies the agent, adds the
  `bastions` plugin to `my.system.cloud.oci.plugins`, hardens sshd for bastion use
  (public-key auth only, password auth off, `authorizedKeysInHomedir = true` so
  session keys have a place to land), distributes durable bastion keys from
  `users.users.<u>.openssh.authorizedKeys.keys` to `/etc/ssh/authorized_keys.d/<u>`,
  and creates `~/.ssh` for `bastion.targetUsers` via tmpfiles. Nothing here touches
  an agent install that does not use Bastion.
- `tests/modules/cloud/oci.nix`: a runNixOSTest with two nodes. `machine` enables
  Bastion; even in a sandbox with no OCI reachability, it verifies service unit
  enablement, plugin binary mirroring, placement of `agent.yml` / `ExecStart`, that
  sshd's `authorizedkeysfile` includes `%h/.ssh/authorized_keys`, and distribution of
  the durable key. `agentOnly` is the negative case: with only
  `my.system.cloud.oci.enable` set, no `bastions` plugin, no `~/.ssh`, and no enabled
  sshd may appear.

Agent-only install (monitoring etc., no Bastion):

```nix
my.system.cloud.oci = {
  enable = true;
  plugins = [ "gomon" ];   # bastions not included
};
```

Example Bastion usage (add to a machine configuration):

```nix
my.system.cloud.oci.bastion = {
  enable = true;
  targetUsers = [ "alice" ];
  authorizedKeys.alice = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI... <your bastion public key>"
  ];
};
# bastion.enable already adds `bastions`; set plugins only to add more.
# unifiedmonitoring crash-loops on NixOS because the binary's OS allowlist does
# not include it, so it is never enabled by default.
```

## 2.5 Reducing the agent footprint

Upstream cadences assume a dedicated instance. On a small box slow them down
through these options (all under `my.system.cloud.oci`):

| Option | Upstream | What does |
|------|------|-----------|
| `pluginConfig.gomon.telemetryInterval` | `10s` | How often monitoring plugin samples CPU/memory/disk metrics. This the main wakeup source; `60s` or `300s` cuts proportionally. |
| `pluginConfig.gomon.telemetryBatchSize` | `6` | Samples buffered per upload. Lower means more HTTP round trips; leave 6 and raise interval instead. |
| `pluginConfig.bastions.controlPlaneCadence` | `10` | Multiples 60s between control-plane polls bastion sessions. Raise only if slower session updates tolerated. |
| `healthCheckInterval` | `10m` | `pluginHealthCheckInterval`: how often the agent checks plugin health and restarts failed ones. |
| `restartSec` | `15` | systemd `RestartSec`. Raise it where plugin cannot register would otherwise restart every few seconds. |
| `cpuQuota` | none | systemd `CPUQuota`, e.g. `"20%"`. A cgroup ceiling: throttles rather than polling less, so treat as backstop. |
| `memoryMax`, `nice`, `oomScoreAdjust` | none | systemd `MemoryMax`, `Nice`, `OOMScoreAdjust` for prioritising everything else on box. |

Example:

```nix
my.system.cloud.oci = {
  healthCheckInterval = "30m";
  pluginConfig.gomon.telemetryInterval = "300s";
  cpuQuota = "20%";
  nice = 10;
  restartSec = 300;
};
```

`pluginConfig` rewrites only top-level keys in the config.yml Oracle ships, so
comments, nested blocks and keys you did not name keep upstream values. Keys a
plugin does not recognise are ignored. After changing anything here run
`systemctl restart oracle-cloud-agent` and check
`/var/log/oracle-cloud-agent/agent.log`.

If metrics not needed at all, drop the plugin instead: `plugins = [ ]` with
`bastion.enable = true` keeps only Bastion.

### Caveats

- **Do not set sshd `ListenAddress`.** The NixOS module emits
  `AddressFamily any|inet` automatically, and specifying `ListenAddress` breaks
  Bastion sessions.
- The Bastion plugin writes session keys into the target user's
  `~/.ssh/authorized_keys`. NixOS does not remove this file during
  `nixos-rebuild`, so agent-injected keys disappear naturally when their TTL
  expires. Declare durable keys in `authorizedKeys` so port forwarding also works.
- To update the `snap` pin, fetch the stable `revision` and `.download.url` from
  `curl -H 'Snap-Device-Series: 16' https://api.snapcraft.io/v2/snaps/info/oracle-cloud-agent`,
  download the `.snap` for both architectures, run `sha256sum`, and update
  `rev`/`sha256` in `oracle-cloud-agent.nix`.
- Running the agent without Bastion leaves `services.openssh` entirely alone; set it
  up yourself in that case (the Bastion module is the only thing that enables sshd).

## 3. OCI-side setup

### 3.1 VCN / subnet / gateway

- Place Bastion and the target in the same VCN, and create the Bastion with the
  target's subnet as `--target-subnet-id` (the name must be alphanumeric only).
- To use the agent on a target in a private subnet, you need a **service gateway**
  (or an internet gateway / NAT gateway) plus route rules to it. The agent must
  reach the OCI control plane (`iaas.<region>.oraclecloud.com`, etc.) and IMDS.

### 3.2 Security list / NSG ingress rule

Add a rule to the target subnet allowing TCP/22 from the Bastion private endpoint
IP as a `/32` (not your own IP).

```json
[{
  "direction":"INGRESS","protocol":"6",
  "source":"<bastion-private-endpoint-IP>/32","sourceType":"CIDR_BLOCK",
  "destinationType":"CIDR_BLOCK","destination":"<target-subnet-CIDR>",
  "isStateless":false,"description":"oci-bastion tcp/22",
  "tcpOptions":{"destinationPortRange":{"min":22,"max":22}}
}]
```

With an NSG: `oci network nsg rules add --nsg-id <nsg-ocid> --security-rules file://rule.json`.
With a security list: read the existing rules, append with `jq`, and run
`oci network security-list update --ingress-security-rules file://merged.json`.

### 3.3 Create the Bastion

```bash
export BASTION_OCID=$(oci bastion bastion create \
  --bastion-type STANDARD \
  --compartment-id "$COMPARTMENT_OCID" \
  --target-subnet-id "$TARGET_SUBNET_OCID" \
  --client-cidr-list "[$CLIENT_CIDR]" \
  --name nixosbastion \
  --wait-for-state SUCCEEDED \
  --query 'data.id' --raw-output)
```

`--client-cidr-list` is a JSON string array, and `--wait-for-state SUCCEEDED` waits
for the create work request (`bastion get` has no `--wait-for-state`). After
creation, retrieve the private endpoint IP:

```bash
export BASTION_IP=$(oci bastion bastion get --bastion-id "$BASTION_OCID" \
  --query 'data."private-endpoint-ip-address"' --raw-output)
```

Add this IP as `1.2.3.4/32` to the ingress rule in section 3.2.

### 3.4 IAM

```text
Allow group <g> to manage bastion-family in tenancy
Allow group <g> to manage virtual-network-family in tenancy
Allow group <g> to read instance-family in tenancy
Allow group <g> to read instance-agent-plugins in tenancy
Allow group <g> to inspect work-requests in tenancy
```

Creating a session requires read access to `instance-agent-plugins` (to check the
Bastion plugin's state).

### 3.5 Enable the Bastion plugin (important)

The Bastion plugin is **disabled** by default. Once the agent is running on the
NixOS instance, enable the plugin from the OCI control plane:

```bash
cat > enable-bastion.json <<EOF
{
  "pluginsConfig": [
    { "name": "Bastion", "desiredState": "ENABLED" }
  ]
}
EOF
oci compute instance update --instance-id "$TARGET_INSTANCE_OCID" \
  --agent-config file://enable-bastion.json
```

It can take up to **10 minutes** for the plugin to reach `Running`. Check the
Oracle Cloud Agent tab in the console or use `ListInstanceAgentPlugins`. If
`/var/log/oracle-cloud-agent/plugins/bastions/` exists and `agent.log` contains
`starting plugin:[bastions]`, it succeeded.

> For an unknown OS name (NixOS), `ListInstanceagentAvailablePlugins` fails to
> match the OS and therefore returns **all plugins** (per the API spec), which is
> why the Bastion plugin can be enabled from the console/CLI. However, the plugin
> binary itself may carry an OS allowlist, so note that this is outside any
> supported/verified configuration (see the verified items).

## 4. Applying to NixOS and verifying

Set `my.system.cloud.oci.bastion.enable = true;` in the machine configuration and run
`nixos-rebuild switch`. For the first connection use the public IP and the root
metadata key (the `fetch-ssh-keys` unit writes it once from IMDSv2 to
`/root/.ssh/authorized_keys`); afterwards go through Bastion.

```bash
ssh root@<instance-public-ip>
sudo cp configuration.nix /etc/nixos/configuration.nix   # with my.system.cloud.oci.bastion enabled
sudo nixos-rebuild switch
```

Verification:

```bash
# Agent service
systemctl status oracle-cloud-agent
# Plugins are mirrored to a writable path instead of the Nix store
test -x /var/lib/oracle-cloud-agent/plugins/bastions/bastions
# exec path in agent.yml
grep bastions /etc/oracle-cloud-agent/agent.yml
# systemd receives -agent-config
grep -- '-agent-config' /etc/systemd/system/oracle-cloud-agent.service
# sshd is configured to accept bastion
sshd -T | grep -E '^(pubkeyauthentication|passwordauthentication|kbdinteractiveauthentication|authorizedkeysfile|addressfamily)'
# Expected: yes / no / no / %h/.ssh/authorized_keys / any|inet
```

Once the Bastion plugin is `Running`, confirm that
`/var/log/oracle-cloud-agent/agent.log` contains `starting plugin:[bastions]`
and that `/var/log/oracle-cloud-agent/plugins/bastions/` has been created.

## 5. Connecting

### Client side (this user's SSH client)

Managed and port-forwarding sessions both end at
`host.bastion.<region>.oci.oraclecloud.com`, which still uses ssh-rsa. OpenSSH
8.8+ dropped ssh-rsa from its default host key and pubkey algorithms, so a
modern client fails with `no mutual signature algorithm` unless it is relaxed
for that host:

```nix
# home-manager-base: modules/cloud/oci/
my.home.cloud.oci.enable = true;
```

That adds a `programs.ssh.matchBlocks` entry for the Bastion host (and any host
glob you add via `my.home.cloud.oci.bastion.hosts`) carrying
`HostKeyAlgorithms = "+ssh-rsa"`, `PubkeyAcceptedAlgorithms = "+ssh-rsa"` and
`KexAlgorithms = "+curve25519-sha256,ecdh-sha2-nistp256"`. The leading `+`
appends to the client-wide policy rather than replacing it, so every other host
keeps the modern AEAD/PQC-first defaults. Customise the block through
`my.home.cloud.oci.bastion.extraOptions` if a different set is needed.

### Managed SSH (agent required)

```bash
SESSION_OCID=$(oci bastion session create-managed-ssh \
  --bastion-id "$BASTION_OCID" \
  --display-name managed-ssh-nixos \
  --target-resource-id "$TARGET_INSTANCE_OCID" \
  --target-os-username "$TARGET_USER" \
  --target-port 22 \
  --ssh-public-key-file "$KEY.pub" \
  --session-ttl "$SESSION_TTL" \
  --wait-for-state SUCCEEDED \
  --query 'data.id' --raw-output)

oci bastion session get --session-id "$SESSION_OCID" \
  --query 'data."ssh-metadata".command' --raw-output
```

Run the printed `ssh` command (it uses ProxyCommand through
`host.bastion.<region>.oci.oraclecloud.com`). When done,
`oci bastion session delete --session-id <ocid> --force`.

Without the agent, `create-managed-ssh` fails, so use port forwarding from
section 6.

### Port forwarding (agent not required)

Use `oci-bastion-setup.sh` (`MODE=port-forwarding`) from `t_f7964db3`, or:

```bash
SESSION_OCID=$(oci bastion session create-port-forwarding \
  --bastion-id "$BASTION_OCID" --target-private-ip "$TARGET_PRIVATE_IP" \
  --target-port 22 --ssh-public-key-file "$KEY.pub" \
  --session-ttl "$SESSION_TTL" --wait-for-state SUCCEEDED --query 'data.id' --raw-output)

ssh -i "$KEY" -N -L 8022:"$TARGET_PRIVATE_IP":22 -p 22 "$SESSION_OCID@host.bastion.<region>.oci.oraclecloud.com"
# In another terminal: ssh -i "$KEY" -p 8022 "$TARGET_USER"@localhost
```

The session's public key is injected only once, at creation, into the target
user's `~/.ssh/authorized_keys`, and removed at TTL expiry. Durable keys are
already declared via `authorizedKeys` in section 2.

## 6. Troubleshooting

| Symptom | Cause and remedy |
|------|-----------|
| Managed SSH fails immediately | The Bastion plugin is not enabled/not running. Set Bastion to ENABLED with `oci compute instance update --agent-config` and wait up to 10 minutes. |
| Plugin stays `Stopped` | The private subnet lacks a service gateway/IGW/NAT and route rules. The agent cannot reach the control plane. |
| `Permission denied (publickey)` | The client key is missing from `users.users.<u>.openssh.authorizedKeys.keys` (set via `my.system.cloud.oci.bastion.authorizedKeys`), or `authorizedKeysInHomedir` is disabled. |
| `Plugin Bastion not present` | The instance cannot fetch the plugin over the internet/service gateway (per Oracle's learning docs). |
| `sshd` is not listening on 22 | Set `services.openssh.enable = true` and `openFirewall = true`, or simply `my.system.cloud.oci.bastion.enable = true`. The NixOS firewall is opened by the sshd module. |
| Any plugin reports `Unrecognized remote plugin message` and `monitoring.log` says `open /var/lib/oracle-cloud-agent/tmp/pluginNNN: no such file or directory` | The go-plugin handshake socket directory is missing. The agent points each plugin at `<statedir>/tmp` but nothing creates it, so every plugin aborts before the handshake. `preStart` creates it; make sure the unit actually ran its `preStart` (or create `/var/lib/oracle-cloud-agent/tmp` by hand when testing). |

## 7. Verification status (basis for this document)

- The sha256 of the `oracle-cloud-agent` snap (rev 119 x86_64 / rev 120 aarch64, id `ltx4XjES2e2ujitNIuO5GxPYDM6lp6ry`) was verified for both architectures by downloading it directly from Oracle's official snap channel. It matches void-oci's packaging.
- OCI API spec: `ListInstanceagentAvailablePlugins` returns **all plugins** when `osName` does not match; therefore the Bastion plugin enablement request can be issued on NixOS.
- Oracle official docs: the Bastion plugin is disabled by default, reaches `Running` within 10 minutes of enablement, and plugin deployment requires reachability via the internet/service gateway.
- `t_f7964db3`: `configuration.nix` was evaluated and validated against nixpkgs 25.05 (11/11 option checks); `oci-bastion-setup.sh` passes `bash -n`; OCI CLI flags were verified against oci-cli 3.96.3 generated sources and SDK models.

**Not verified (sandbox limitations):** `nixos-rebuild switch` / full system build
(the Nix store daemon is not writable), actual agent registration and managed SSH
session establishment on OCI, and the contents of the bastion plugin's `config.yml`
(the snap's squashfs was not unpacked or inspected in this environment). Confirm
these when applying on a real instance.

## Sources

- [t_bce31b9d] NixOS on OCI + declarative SSH research (nixpkgs oci-image.nix / oci-common.nix)
- [t_d2e68482] OCI Bastion requirements research (official Oracle doc URLs, HTTP 200 verified)
- [t_f7964db3] NixOS OCI Bastion guide + configuration.nix + oci-bastion-setup.sh
- Oracle docs: Bastion Overview, Managing Plugins with Oracle Cloud Agent, Create managed SSH session, Instance metadata (IMDSv2), ListInstanceagentAvailablePlugins API spec
- https://github.com/brdelphus/void-oci (Oracle Cloud Agent snap packaging prior art)
