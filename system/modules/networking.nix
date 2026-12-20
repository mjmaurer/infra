# TROUBLESHOOTING
# Nixos - sometimes DNS gets in a bad state. Run:
# sudo resolvectl flush-caches
# sudo resolvectl reset-server-features
# sudo systemctl restart systemd-resolved
{
  lib,
  config,
  isDarwin,
  derivationName,
  pkgs,
  ...
}:
let
  cfg = config.modules.networking;
  hostname = derivationName;
  isNixOS = !isDarwin;
  tailscaleInterface = "tailscale0"; # Default
  advertiseRoutesFlags = lib.optionals cfg.tailscaleSubnetRouter.enabled [
    "--advertise-routes=${cfg.tailscaleSubnetRouter.subnet}"
  ];
  # Must support DNSSEC
  nameservers = [
    "1.1.1.1#one.one.one.one"
    "1.0.0.1#one.one.one.one"
    "8.8.8.8#dns.google"
    "8.8.4.4#dns.google"
  ];
in
{
  options.modules.networking = {
    minimalInstall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Disable sops and Tailscale setup for minimal installs.";
    };
    wiredInterfaces = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "networkctl list / ip link. A list of names for the primary wired network interfaces (e.g., eno1, eth0).";
      example = [
        "eth0"
        "eno1"
      ];
    };
    wirelessInterfaces = lib.mkOption {
      type = lib.types.nullOr (lib.types.listOf lib.types.str);
      default = null;
      description = "A list of names for the wireless network interfaces (e.g., wlan0, wlp2s0). Set to null if no wireless interfaces are present or should be managed by systemd-networkd.";
      example = [ "wlan0" ];
    };
    tailscaleIPRange = lib.mkOption {
      type = lib.types.str;
      default = "100.64.0.0/10";
      description = "The IP range used by Tailscale.";
    };
    # On client, need to either:
    # - `tailscale up --accept-routes=true`
    # - or in GUI:
    # On Admin page:
    # - For machine: approve the routes
    # - Add to access control list
    tailscaleSubnetRouter = lib.mkOption {
      type = lib.types.submodule {
        options = {
          enabled = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Enable this machine as a Tailscale subnet router.";
          };
          subnet = lib.mkOption {
            type = lib.types.str;
            default = "";
            description = "Subnet to advertise via Tailscale";
          };
        };
      };
      default = { };
      description = "Advertise a subnet to the tailnet from this machine.";
    };
    # On Admin page, for the machine: approve "Use as exit node" (or auto-approve it for a tag
    # with `autoApprovers.exitNode` in the ACL policy).
    tailscaleExitNode = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Advertise this machine as a Tailscale exit node. Applied with `tailscale set` on every
        activation, so a host with this off stops advertising after its next rebuild.
      '';
    };
  };

  config = lib.mkMerge [
    {
      # In all systems, the flake depends on hostname already being set.
      # However, we still set it here to be explicit.
      networking.hostName = hostname;
    }

    (
      if isDarwin then
        {
          networking = {
            computerName = derivationName;
          };
          # Tailscale is managed by Homebrew on Darwin
        }
      else
        # NixOS
        {
          systemd.network = {
            enable = true;

            wait-online = {
              anyInterface = true;
              timeout = 10;
            };

            networks = lib.mkMerge [
              {
                "10-wired" = {
                  matchConfig.Name = cfg.wiredInterfaces;
                  networkConfig = {
                    DHCP = "ipv4";
                  };
                  dhcpV4Config = {
                    SendHostname = true;
                    UseDNS = false;
                    # optional: avoids DHCP search-domain chaos:
                    UseDomains = false;
                  };
                  dns = nameservers;
                };
              }
              (lib.mkIf (cfg.wirelessInterfaces != null) {
                "20-wireless" = {
                  matchConfig.Name = cfg.wirelessInterfaces;
                  networkConfig = {
                    DHCP = "ipv4";
                  };
                  dhcpV4Config = {
                    SendHostname = true;
                    UseDNS = false;
                    UseDomains = false;
                  };
                  dns = nameservers;
                };
              })
            ];
          };

          # Chose systemd-networkd over dhcpcd (viable) and NetworkManager (imperative POS)
          networking = {
            dhcpcd.enable = lib.mkForce false;
            # Need to to override hardware-configuration.nix, which sets this to true
            useDHCP = lib.mkForce false;
            networkmanager.enable = lib.mkForce false;

            # Enable wpa_supplicant
            wireless.enable = (cfg.wirelessInterfaces != null);
            # Used by systemd-resolved
            nameservers = nameservers;

            # Could disable ipv6 if worried about attack surface
            # enableIPv6 = false;

            firewall = lib.mkIf (!cfg.minimalInstall) {
              enable = true;
              # Always allow traffic from Tailscale network
              trustedInterfaces = [ tailscaleInterface ];
            };
          };
          # if we wanted dhcpcd:
          # dhcpcd.extraConfig = ''
          #   hostname ${derivationName}
          # '';

          # Enable systemd-resolved for DNS management
          services.resolved = {
            enable = true;
            settings.Resolve = {
              DNSSEC = "allow-downgrade";
              DNSOverTLS = "opportunistic";
              FallbackDNS = nameservers;
            };
          };

          # ---- NOTE -----: Might need to refresh the authKeyFile for a headless machine when changing this
          services.tailscale = lib.mkIf (!cfg.minimalInstall) {
            enable = true;
            package = pkgs.tailscale;
            openFirewall = true;
            interfaceName = tailscaleInterface;
            # "server" turns on IP forwarding, which subnet routers and exit nodes both need.
            useRoutingFeatures =
              if cfg.tailscaleSubnetRouter.enabled || cfg.tailscaleExitNode then "server" else "none";
            disableTaildrop = lib.mkDefault false;
            # Only used by the first `tailscale up` (when the auth key is consumed).
            extraUpFlags =
              advertiseRoutesFlags ++ lib.optionals cfg.tailscaleExitNode [ "--advertise-exit-node" ];
            # Re-applied by tailscaled-set.service on every activation, so what a host advertises
            # follows this config: explicit true/false moves the exit node between hosts with a
            # rebuild instead of a manual `tailscale set`. Routes advertised by hand on hosts that
            # are not subnet routers are left alone.
            extraSetFlags = [
              "--advertise-exit-node=${lib.boolToString cfg.tailscaleExitNode}"
            ]
            ++ advertiseRoutesFlags;
            authKeyFile = if cfg.minimalInstall then null else config.sops.secrets.oneTimeTailscaleAuthKey.path;
          };
          services.fail2ban = lib.mkIf (!cfg.minimalInstall) {
            enable = true;
            maxretry = 5;
            # Tailscale Range
            ignoreIP = [ cfg.tailscaleIPRange ];
            bantime = "15m";
            # jails = {
            #   nginx-nohome-iptables.settings = {
            #     filter = "nginx-noscript";
            #     action = ''iptables-multiport[name=HTTP, port="http,https"]'';
            #     logpath = "/var/log/nginx/error.log";
            #     backend = "auto";
            #     findtime = 600;
            #     bantime = 600;
            #     maxretry = 5;
            #   };
            # };
          };
          # Impermanence
          # environment.persistence = {
          #   "/persist".directories = [ "/var/lib/tailscale" ];
          # };
        }
    )
  ];
}
