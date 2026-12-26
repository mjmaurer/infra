# Hardening for birch. The shared modules assume a trusted tailnet (every port open on
# tailscale0, SSH open on every interface); birch opens only what is listed: SSH, plus the
# ports its app modules add to networking.firewall.interfaces.tailscale0.allowedTCPPorts
# (bobby.nix, openwebui.nix). Postgres and anything else that binds every address stays
# unreachable from other machines.
#
# The host firewall here and the Tailscale ACLs (admin console, not in this repo) back each
# other up: the ACLs decide who may reach birch over the tailnet, the firewall makes sure the
# only things to reach are the listed ports and that the LAN is not a way around the ACLs.
#
# The forwarding filter matters when birch is used as an exit node (turned on by hand, see
# README.md): other devices' internet traffic then passes through this box.
{
  config,
  lib,
  username,
  ...
}:
let
  tailscaleInterface = config.services.tailscale.interfaceName;
  sshPorts = config.services.openssh.ports;
  # Every TCP port the NixOS firewall would allow on tailscale0: SSH (set below) and whatever
  # the app modules add.
  tailnetPorts =
    lib.unique
      config.networking.firewall.interfaces.${tailscaleInterface}.allowedTCPPorts;

  # Destinations an exit-node client must never reach through birch: everything that is not
  # the public internet. Tailscale's `autogroup:internet` already excludes most of these when
  # the ACLs are right; this holds even when they are not.
  privateV4 = [
    "10.0.0.0/8"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "169.254.0.0/16" # link-local
    "100.64.0.0/10" # CGNAT / tailnet
    "172.48.0.0/24" # home LAN (not RFC 1918)
  ];
  privateV6 = [
    "fc00::/7" # unique local
    "fe80::/10" # link-local
  ];
  # Both filters live in the mangle table: tailscaled inserts its own chains at the top of the
  # filter table's INPUT and FORWARD, and they accept everything arriving on tailscale0 before
  # the NixOS firewall chain (nixos-fw) is consulted.
  forwardChain = "exit-no-private";
  inputChain = "tailnet-ssh-only";
  # Replies to connections that started on this side pass (e.g. a container on the podman
  # bridge calling a tailnet host); an exit-node client's first packet to a private address is
  # never part of an established connection, so it is still dropped.
  forwardRules =
    nets:
    "-A ${forwardChain} -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN\n"
    + lib.concatMapStrings (net: "-A ${forwardChain} -d ${net} -j DROP\n") nets;
  # What the tailnet may reach on birch itself: sshd, the app ports, and replies to
  # connections birch opened.
  # (Exit-node DNS and other peer API traffic is handled inside tailscaled, not by the kernel.)
  inputRules = ''
    -A ${inputChain} -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
  ''
  + lib.concatMapStrings (port: ''
    -A ${inputChain} -p tcp --dport ${toString port} -j RETURN
  '') tailnetPorts
  + ''
    -A ${inputChain} -j DROP
  '';
  # One chain hooked into one built-in chain for packets arriving on tailscale0. Idempotent,
  # because the firewall re-runs this on reload.
  install =
    cmd: hook: chain: chainRules:
    ''
      ${cmd} -w -t mangle -N ${chain} 2>/dev/null || true
      ${cmd} -w -t mangle -F ${chain}
    ''
    + lib.concatMapStrings (rule: ''
      ${cmd} -w -t mangle ${rule}
    '') (lib.filter (r: r != "") (lib.splitString "\n" chainRules))
    + ''
      ${cmd} -w -t mangle -D ${hook} -i ${tailscaleInterface} -j ${chain} 2>/dev/null || true
      ${cmd} -w -t mangle -A ${hook} -i ${tailscaleInterface} -j ${chain}
    '';
  remove = cmd: hook: chain: ''
    ${cmd} -w -t mangle -D ${hook} -i ${tailscaleInterface} -j ${chain} 2>/dev/null || true
    ${cmd} -w -t mangle -F ${chain} 2>/dev/null || true
    ${cmd} -w -t mangle -X ${chain} 2>/dev/null || true
  '';
in
{
  # The rules below are written for the iptables firewall backend.
  assertions = [
    {
      assertion = !config.networking.nftables.enable;
      message = "birch/hardening.nix: the tailnet filters use iptables; port it before enabling nftables.";
    }
  ];

  # ------------------------------- Firewall -------------------------------
  networking.firewall = {
    # networking.nix trusts tailscale0 entirely. Here the tailnet only gets SSH and the
    # ports the app modules list for this interface.
    # ("lo" is the NixOS default that mkForce would otherwise drop.)
    trustedInterfaces = lib.mkForce [ "lo" ];
    interfaces.${tailscaleInterface}.allowedTCPPorts = sshPorts;
    # Nothing is opened on the LAN: the app hosts share it, and Tailscale ACLs don't apply
    # there. (Tailscale's own UDP port stays open for direct connections.)
    allowPing = false;

    # 1. Only the listed ports from the tailnet. The `interfaces` rules are what nixos-fw
    #    would allow, but Tailscale's accept rule runs first, so the limit is enforced here.
    # 2. Exit-node traffic is forwarded, so INPUT rules don't cover it: drop anything an
    #    exit-node client sends to a private destination.
    extraCommands =
      install "iptables" "INPUT" inputChain inputRules
      + install "ip6tables" "INPUT" inputChain inputRules
      + install "iptables" "FORWARD" forwardChain (forwardRules privateV4)
      + install "ip6tables" "FORWARD" forwardChain (forwardRules privateV6);
    extraStopCommands =
      remove "iptables" "INPUT" inputChain
      + remove "ip6tables" "INPUT" inputChain
      + remove "iptables" "FORWARD" forwardChain
      + remove "ip6tables" "FORWARD" forwardChain;
  };

  # --------------------------------- SSH ----------------------------------
  # Reachable over Tailscale only (ssh.nix opens it everywhere). If Tailscale is down the
  # way in is the console; the LUKS unlock at boot (`birch-init`, see boot.nix) is a separate
  # sshd in initrd that only runs the unlock and is not affected.
  services.openssh = {
    openFirewall = lib.mkForce false;
    settings = {
      PermitRootLogin = lib.mkForce "no";
      AllowUsers = [ username ];
      KbdInteractiveAuthentication = false;
      X11Forwarding = false;
    };
  };

  # ------------------------------- Tailscale ------------------------------
  services.tailscale = {
    disableTaildrop = true;
  };

  # -------------------------------- Kernel --------------------------------
  security.protectKernelImage = true; # no kexec, no hibernation
  boot.kernel.sysctl = {
    "kernel.kptr_restrict" = 2;
    "kernel.dmesg_restrict" = 1;
    "kernel.unprivileged_bpf_disabled" = 1;
    "net.core.bpf_jit_harden" = 2;
    "kernel.yama.ptrace_scope" = 1;
    "kernel.sysrq" = 0;

    # A router that forwards for others should not be steerable by ICMP or source routing.
    "net.ipv4.conf.all.accept_redirects" = 0;
    "net.ipv4.conf.default.accept_redirects" = 0;
    "net.ipv4.conf.all.secure_redirects" = 0;
    "net.ipv4.conf.default.secure_redirects" = 0;
    "net.ipv6.conf.all.accept_redirects" = 0;
    "net.ipv6.conf.default.accept_redirects" = 0;
    "net.ipv4.conf.all.send_redirects" = 0;
    "net.ipv4.conf.default.send_redirects" = 0;
    "net.ipv4.conf.all.accept_source_route" = 0;
    "net.ipv6.conf.all.accept_source_route" = 0;
    "net.ipv4.icmp_echo_ignore_broadcasts" = 1;
    "net.ipv4.tcp_syncookies" = 1;
  };

  # --------------------------------- Misc ---------------------------------
  # Only admins talk to the Nix daemon.
  nix.settings.allowed-users = [ "@wheel" ];
  # No core dumps on disk (they can hold key material from tailscaled or sshd).
  systemd.coredump.settings.Coredump.Storage = "none";
  # nano, perl, rsync and strace are not needed here.
  environment.defaultPackages = lib.mkForce [ ];
}
