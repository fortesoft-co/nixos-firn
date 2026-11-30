# services.firn.tunnelConfig: the provider that puts this host's names on the
# internet and proves it owns them for certificates, with that provider's own
# credentials. Imported by path by web and authentik (one file, imported
# once). It fills in the settings underneath as defaults: web.acme, and
# services.cloudflared-tunnel where nixos-cloudflared is imported.
{
  config,
  lib,
  options,
  ...
}:
with lib;
let
  cfg = config.services.firn.tunnelConfig;
  cf = cfg.cloudflare;
  inherit (import ../../lib/types.nix { inherit lib; }) secretPath;

  # What differs between providers, beyond their credentials.
  providers.cloudflare.clientAddressHeader = "CF-Connecting-IP";

  isCloudflare = cfg.provider == "cloudflare";
  tunnelSet = cf.tunnel.accountIdFile != null || cf.tunnel.apiTokenFile != null;
  tunnelComplete = cf.tunnel.accountIdFile != null && cf.tunnel.apiTokenFile != null;
  hasTunnelModule = options.services ? cloudflared-tunnel;
in
{
  options.services.firn.tunnelConfig = {
    provider = mkOption {
      type = types.enum (attrNames providers);
      default = "cloudflare";
      description = ''
        Who answers for this host's names on the internet: holds the DNS
        zone certificates are proven in, and carries public vhosts through
        its tunnel. One at a time; its settings are under its name. Nothing
        happens until credentials are set there.
      '';
    };

    cloudflare = {
      dnsTokenFile = mkOption {
        type = types.nullOr secretPath;
        default = null;
        example = "/run/secrets/cloudflare-dns";
        description = ''
          Runtime path to a file holding a Cloudflare API token with
          Zone › DNS › Edit and Zone › Zone › Read, readable by root. It
          answers the DNS-01 challenges for certificates, LAN-only names
          included, so it's needed without a tunnel too. null = set
          services.firn.web.acme yourself.
        '';
      };

      tunnel = {
        accountIdFile = mkOption {
          type = types.nullOr secretPath;
          default = null;
          example = "/run/secrets/cloudflare-account-id";
          description = ''
            Runtime path to a file holding the Cloudflare account ID,
            readable by root. With apiTokenFile, turns the tunnel on
            (services.cloudflared-tunnel). null = no tunnel.
          '';
        };

        apiTokenFile = mkOption {
          type = types.nullOr secretPath;
          default = null;
          example = "/run/secrets/cloudflare-tunnel";
          description = ''
            Runtime path to a file holding a Cloudflare API token with
            Account › Cloudflare Tunnel › Edit, Zone › DNS › Edit and
            Zone › Zone › Read, readable by root. It creates the tunnel and
            its public records. May be the same file as dnsTokenFile.
          '';
        };
      };
    };

    clientAddressHeader = mkOption {
      type = types.str;
      internal = true;
      readOnly = true;
      default = providers.${cfg.provider}.clientAddressHeader;
      description = "Header the provider's tunnel sets to the client's address; clients can't set it through the tunnel.";
    };
  };

  config = mkMerge [
    {
      assertions = [
        {
          assertion = isCloudflare && tunnelSet -> tunnelComplete;
          message = "services.firn.tunnelConfig.cloudflare.tunnel needs both accountIdFile and apiTokenFile.";
        }
        {
          assertion = isCloudflare && tunnelSet -> hasTunnelModule;
          message = "services.firn.tunnelConfig.cloudflare.tunnel needs nixos-cloudflared: import nixosModules.default of nixos-firn, or nixos-cloudflared's own module.";
        }
      ];
    }
    (optionalAttrs (options.services.firn ? web) {
      services.firn.web.acme = mkIf (isCloudflare && cf.dnsTokenFile != null) {
        dnsProvider = mkDefault "cloudflare";
        dnsCredentials = mkDefault { CLOUDFLARE_DNS_API_TOKEN = cf.dnsTokenFile; };
      };
    })
    (optionalAttrs hasTunnelModule {
      services.cloudflared-tunnel = mkIf (isCloudflare && tunnelComplete) {
        enable = mkDefault true;
        accountIdFile = mkDefault cf.tunnel.accountIdFile;
        apiTokenFile = mkDefault cf.tunnel.apiTokenFile;
      };
    })
  ];
}
