# birch

The home app server: Bobby (two bots, `bobby.nix`), their Postgres, and Open WebUI behind
Caddy (`openwebui.nix`). Same hardware as maple, headless. Config: `default.nix` (host),
`hardening.nix` (firewall, SSH, kernel), `system/common/headless-minimal.nix` (profile).
It can also be the tailnet's exit node, switched on by hand when one is needed (below).

What the hardening does:

- Over Tailscale, only SSH (port 2222) and the app ports are reachable: 8000 and 8002
  (Bobby, proxied by bluejay) and 443 (Open WebUI). On the LAN nothing is, apart from
  Tailscale's own UDP port. If Tailscale is down, the way in is the console.
- Postgres listens on every address but is not reachable from other machines.
- Exit-node clients cannot reach private addresses (the home LAN, other tailnet devices)
  through birch, only the public internet.
- SSH: `mjmaurer` only, keys only, no root. Taildrop is off.

State lives under `/var/lib` on the NVMe: `postgresql`, `postgresql-backups` (nightly dumps,
14 days), `bobby/<instance>/uploads`, `openwebui`. `/data` (the 2TB SSD) is not used by any
service.

## Placeholders to fill in before installing

Follow the root README (`Pre-Install` and `Install: NixOS`). The birch-specific parts:

1. **Host keys and sops.** `nix develop ".#new-host" --option experimental-features "nix-command flakes"` (answer yes to initrd keys and the LUKS
   key). In `.sops.yaml`, uncomment the three `birch` blocks and paste the age key it prints.
   Then let birch read the shared host secrets (user passwords):
   `sops updatekeys system/modules/sops/vault/nixos-host.yaml`
1. **Tailscale auth key.** Admin console > Settings > Keys > Generate auth key: one-time,
   pre-approved, with the tag the tailnet policy uses for servers. Then
   `sops system/machines/birch/secrets.yaml` and add `oneTimeTailscaleAuthKey: tskey-auth-...`.
   birch does not build until this file exists.
1. **Disks.** Both are set: the internal NVMe (root, `disko.nix`) and the 2TB SATA SSD
   (`/data`, `disko-patches/data1.nix`). The install formats both with the same passphrase,
   and one passphrase entry at boot unlocks both. The SSD is optional at boot: without it
   birch still comes up, with `/data` empty. To add the SSD to a birch that was installed
   without it, run `sudo ./system/machines/birch/disko-patches/data1.sh` there, then rebuild.
1. **Hardware config.** `hardware-configuration.nix` is birch's own, generated during the
   install. A reinstall with the `--generate-hardware-config` flag of the nixos-anywhere
   command in the root README overwrites it; commit the result.
1. **Check while on the live ISO** that the NIC still uses `e1000e`
   (`lspci -k | grep -iA8 ethernet`) and that the interface is named `en*` or `eth*`
   (`networkctl list`). Both are assumed by `system/modules/hardware/skylake-mini.nix`.

After the first boot, test the remote unlock once (`sshk root@birch-init`), then
`sshk mjmaurer@birch` over Tailscale.

## Tailscale settings on the host

What a host advertises to the tailnet is not in this repo. It is set by hand and kept in
tailscaled's own state (`/var/lib/tailscale`), so it survives rebuilds and reboots. To use
birch as an exit node for a while, and to stop again:

```sh
sudo tailscale set --advertise-exit-node --ssh=false --accept-routes=false
sudo tailscale set --advertise-exit-node=false
```

## Tailscale admin console

The tailnet policy is not in this repo, and neither is what it allows. birch needs: the
host that proxies Bobby (bluejay) allowed to reach its ports 8000 and 8002, birch allowed to
reach the voice service and Radarr on their hosts, and your own devices allowed to reach
443. An exit node also has to be approved under Machines > birch > Edit route settings.
The firewall in `hardening.nix` narrows whatever the policy says to SSH and the app ports.
