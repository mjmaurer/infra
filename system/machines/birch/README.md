# birch

The tailnet's exit node, and nothing else: same hardware as maple, no containers, no app
services, no desktop. Config: `default.nix` (host), `hardening.nix` (firewall, SSH, kernel),
`system/common/headless-minimal.nix` (profile).

What the hardening does:

- Over Tailscale, only SSH (port 2222) is reachable. On the LAN nothing is, apart from
  Tailscale's own UDP port. If Tailscale is down, the way in is the console.
- Exit-node clients cannot reach private addresses (the home LAN, other tailnet devices)
  through birch, only the public internet.
- SSH: `mjmaurer` only, keys only, no root. Taildrop is off.

## Placeholders to fill in before installing

Follow the root README (`Pre-Install` and `Install: NixOS`). The birch-specific parts:

1. **Host keys and sops.** `nix develop ".#new-host" --option experimental-features "nix-command flakes"` (answer yes to initrd keys and the LUKS
   key). In `.sops.yaml`, uncomment the three `birch` blocks and paste the age key it prints.
   Then let birch read the shared host secrets (user passwords):
   `sops updatekeys system/modules/sops/vault/nixos-host.yaml`
1. **Tailscale auth key.** Admin console > Settings > Keys > Generate auth key: one-time,
   pre-approved, tag `tag:exit-node` (create the tag first, see below). Then
   `sops system/machines/birch/secrets.yaml` and add `oneTimeTailscaleAuthKey: tskey-auth-...`.
   birch does not build until this file exists.
1. **Disk ID.** Boot birch from the live ISO, run `ls -l /dev/disk/by-id/`, and put the
   whole-disk `wwn-0x...` entry in `disko.nix` (replacing `REPLACE-ME-birch-main-disk`).
1. **Hardware config.** `hardware-configuration.nix` is a copy of maple's. The
   `--generate-hardware-config` flag of the nixos-anywhere command in the root README
   overwrites it with birch's own; commit the result.
1. **Check while on the live ISO** that the NIC still uses `e1000e`
   (`lspci -k | grep -iA8 ethernet`) and that the interface is named `en*` or `eth*`
   (`networkctl list`). Both are assumed by `system/modules/hardware/skylake-mini.nix`.

After the first boot, test the remote unlock once (`sshk root@birch-init`), then
`sshk mjmaurer@birch` over Tailscale.

## Tailscale settings on the host

What a host advertises to the tailnet is not in this repo. It is set once by hand and kept
in tailscaled's own state (`/var/lib/tailscale`), so it survives rebuilds and reboots. On
birch, after the first login:

```sh
sudo tailscale set --advertise-exit-node --ssh=false --accept-routes=false
```

To stop another host advertising: `sudo tailscale set --advertise-exit-node=false` there.

## Tailscale admin console

The ACL policy is not in this repo. Changes needed:

1. **Tag.** Add `"tag:exit-node": ["autogroup:admin"]` to `tagOwners`. birch gets the tag from
   its auth key. Tagged devices have key expiry off, which an exit node needs.
1. **Approve the exit node.** Either Machines > birch > Edit route settings > "Use as exit
   node", or once in the policy: `"autoApprovers": { "exitNode": ["tag:exit-node"] }`.
1. **Take it off maple**, once birch works as the exit node: run
   `sudo tailscale set --advertise-exit-node=false` on maple and untick "Use as exit node"
   under Machines > maple > Edit route settings (leave its subnet route approved). Then pick
   birch as the exit node on each client device.
1. **Tighten the ACLs** so only your own devices reach birch, and only on SSH:

   ```jsonc
   // Admin devices may SSH to birch. Nothing else may reach it.
   { "action": "accept", "src": ["autogroup:admin"], "dst": ["tag:exit-node:2222"] },
   // Your own (untagged) devices may use exit nodes. App hosts may not.
   { "action": "accept", "src": ["autogroup:member"], "dst": ["autogroup:internet:*"] },
   ```

   Then make sure no other rule covers birch: any rule whose `dst` is `*:*` (or `*` in
   grants) includes it, for every `src` in that rule. Narrow those to the tags or hosts they
   are for. Use `autogroup:internet`, not `*`, for exit-node use: it leaves out private
   ranges. A test keeps this from regressing (use the tags or host names of the app hosts):

   ```jsonc
   "tests": [
     { "src": "tag:server", "deny": ["tag:exit-node:2222", "tag:exit-node:22"] },
   ],
   ```
