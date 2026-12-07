# Public sites for Bobby (https://github.com/mjmaurer/bobby-bot). The bots run on maple
# (system/machines/maple/bobby.nix); this host only proxies to them over Tailscale, so the
# Tailscale ACLs must let bluejay reach maple on these ports.
#
#   bobby.place       -> maple:8000  (real bot)
#   test.bobby.place  -> maple:8002  (test bot, follows bobby-bot's :dev images)
{ ... }:
let
  domain = "bobby.place";

  mkSite = upstream: ''
    tls mjmaurer777@gmail.com {
      dns cloudflare {$CLOUDFLARE_API_TOKEN}
      resolvers 1.1.1.1 1.0.0.1
      propagation_timeout 10m
      propagation_delay 1m
    }
    encode zstd gzip
    request_body {
      max_size 100MB
    }
    reverse_proxy ${upstream}
  '';
in
{
  services.caddy.virtualHosts = {
    "${domain}".extraConfig = mkSite "maple:8000";
    "test.${domain}".extraConfig = mkSite "maple:8002";
  };
}
