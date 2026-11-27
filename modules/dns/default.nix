{ config, lib, ... }:
let
  cfg = config.my.system.dns;

  # A source is inline when it contains a newline (blocky picks the type from
  # the content: newline = inline, "http" = URL, else file path). So a single
  # domain still needs a trailing newline, otherwise it is read as a file path.
  # pkgs.formats.yaml emits strings as double-quoted scalars, so a YAML "|"
  # written here would land in the data and fail domain validation.
  inlineList = domains: lib.concatMapStringsSep "\n" (domain: domain) domains + "\n";

  baseSettings = {
    certFile = lib.optionalString (cfg.certFile != null) "/run/credentials/blocky.service/cert.pem";
    keyFile = lib.optionalString (cfg.keyFile != null) "/run/credentials/blocky.service/key.pem";
    log = {
      level = "debug";
      privacy = true;
    };
    ports = {
      dns = 53;
      # http = 4000;
      # https = 8443; # to avoid conflict with reverse-proxy
      tls = 853;
    };
    upstreams = {
      strategy = "strict";
      init.strategy = "fast";
      groups = {
        default = [
          "https://dns11.quad9.net/dns-query" # Quad9 DoH Secured w/ECS: Malware blocking, DNSSEC Validation, ECS enabled
        ];
      };
    };
    customDNS.mapping = cfg.customDomains;
    blocking = {
      loading.strategy = "fast";
      denylists = {
        general = [
          "https://sebsauvage.net/hosts/hosts"
          "https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/fakenews-gambling/hosts" # Unified + fakenews + gambling
          "https://raw.githubusercontent.com/sjhgvr/oisd/main/domainswild2_big.txt"
          "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/hosts/ultimate.txt"
        ];
        ads = [
          "https://blocklistproject.github.io/Lists/ads.txt"
          # Mobile
          "https://raw.githubusercontent.com/r-a-y/mobile-hosts/master/AdguardMobileAds.txt"
          "https://raw.githubusercontent.com/r-a-y/mobile-hosts/master/AdguardCNAMEAds.txt"
          "https://raw.githubusercontent.com/r-a-y/mobile-hosts/master/AdguardCNAMEClickthroughs.txt"
          "https://raw.githubusercontent.com/r-a-y/mobile-hosts/master/AdguardCNAMEMicrosites.txt"
          "https://raw.githubusercontent.com/r-a-y/mobile-hosts/master/EasyPrivacy3rdParty.txt"
          "https://raw.githubusercontent.com/r-a-y/mobile-hosts/master/EasyPrivacySpecific.txt"
          # Youtube
          "https://raw.githubusercontent.com/kboghdady/youTube_ads_4_pi-hole/master/youtubelist.txt"
          # Regional Ads (Japan)
          "https://warui.intaa.net/adhosts/hosts.txt"
          "https://raw.githubusercontent.com/lawnn/adaway-hosts/refs/heads/master/hosts.txt"
          "https://raw.githubusercontent.com/PepperCat-YamanekoVillage/LINE-Ad-Block/refs/heads/main/list.txt" # LINE Ads
        ];
        tracking = [
          "https://blocklistproject.github.io/Lists/tracking.txt"
          "https://github.com/KnightmareVIIVIIXC/AIO-Firebog-Blocklists/raw/main/hostslists/firebogtrack.txt"
          # Mobile
          "https://raw.githubusercontent.com/r-a-y/mobile-hosts/master/AdguardMobileSpyware.txt"
          "https://raw.githubusercontent.com/r-a-y/mobile-hosts/master/AdguardTracking.txt"
          "https://raw.githubusercontent.com/r-a-y/mobile-hosts/master/AdguardCNAME.txt"
        ];
        malicious = [
          "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/hosts/tif.txt"
          "https://s3.amazonaws.com/lists.disconnect.me/simple_malvertising.txt"
          "https://github.com/KnightmareVIIVIIXC/AIO-Firebog-Blocklists/raw/main/hostslists/firebogmal.txt"
        ];
        annoyance = [
          "https://github.com/KnightmareVIIVIIXC/AIO-Firebog-Blocklists/raw/main/hostslists/firebogsus.txt"
          "https://raw.githubusercontent.com/bigdargon/hostsVN/refs/heads/master/hosts"
          "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/gambling.txt"
        ];
        misc = [
          "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/doh-vpn-proxy-bypass.txt"
          "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/dyndns.txt"
          "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/spam-tlds-onlydomains.txt"
        ];
        strict = [
          "https://raw.githubusercontent.com/sjhgvr/oisd/main/domainswild2_nsfw.txt"
          "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/nsfw.txt"
          "https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/porn-social-only/hosts" # porn + social
        ];
      };
      allowlists = {
        general = [
          # For yfinance
          (inlineList [ "fc.yahoo.com" ])
        ];
      }
      // (lib.mapAttrs (_: domains: [ (inlineList domains) ]) cfg.allowlists);
      clientGroupsBlock = {
        default = [
          "general"
          "ads"
          "tracking"
          "malicious"
          "annoyance"
          "misc"
        ];
      }
      // (lib.optionalAttrs (lib.length cfg.blocklists > 0) (
        lib.listToAttrs (map (item: lib.nameValuePair item.host item.category) cfg.blocklists)
      ))
      // cfg.extraBlocklistGroups;
    };
    queryLog.type = "console";
  };

  blockySettings = cfg.extraSettings baseSettings;
in
{
  options.my.system.dns = {
    enable = lib.mkEnableOption "Whether to enable DNS server for ad-blocking.";
    bindAddress = lib.mkOption {
      type = lib.types.str;
      description = "Bind address for DNS server.";
      default = "127.0.0.1";
    };
    certFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      description = "Path to TLS certificate file for DNS over TLS.";
      default = null;
    };
    keyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      description = "Path to TLS key file for DNS over TLS.";
      default = null;
    };
    reloadCommand = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      description = "Command to reload the DNS server configuration. This is useful to apply new TLS certificates after renewal.";
      # To load new TLS certificates after renewal with systemd-creds
      default = "machinectl shell dns-server /run/current-system/sw/bin/systemctl restart blocky.service";
    };
    customDomains = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      description = "Custom domains to resolve to specific IP addresses.";
      default = { };
      example = {
        "mycustomdomain.local" = "10.0.0.1";
        "anotherdomain.test" = "10.0.0.2";
      };
    };
    # Each entry becomes a blocky allowlist group of the same name, inlined as a
    # plain domain list. A wildcard entry such as *.example.com also allows
    # example.com itself.
    allowlists = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      description = "Domains to allow, keyed by blocky allowlist group (category) name. The group only takes effect once clientGroupsBlock assigns it to a client, see extraBlocklistGroups.";
      default = { };
      example = {
        misc = [ "*.test.dpdns.org" ];
      };
    };
    # Merged last into services.blocky.settings, so it overrides anything set
    # above. The function receives the generated settings, which is how to reach
    # inside blocking.* without restating the whole subtree.
    extraSettings = lib.mkOption {
      type = lib.types.functionTo (lib.types.attrsOf lib.types.anything);
      description = "Extra blocky settings merged over the generated services.blocky.settings.";
      default = settings: settings;
      example =
        settings:
        settings
        // {
          blocking.allowlists.misc = [ "*.test.dpdns.org" ];
        };
    };
    # Merged into blocking.clientGroupsBlock. A group referenced here must keep
    # at least one denylist group per client: blocky switches a client to
    # exclusive allow mode when all of its groups hold only allowlist entries.
    extraBlocklistGroups = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      description = "Extra blocking.clientGroupsBlock entries merged into the generated mapping.";
      default = { };
      example = {
        "laptop*" = [
          "general"
          "allow-misc"
        ];
      };
    };
    blocklists = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            host = lib.mkOption {
              type = lib.types.str;
              description = "Host to block.";
            };
            category = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              description = "Categories for the blocked host.";
              default = [ ];
            };
          };
        }
      );
      default = [ ];
      example = [
        {
          host = "localhost";
          category = [
            "default"
            "strict"
          ];
        }
      ];
    };
  };

  config = lib.mkIf cfg.enable {
    # Must use systemd-creds to load TLS credentials because of systemd sandboxing
    # Similar: https://mynixos.com/nixpkgs/option/services.godns.settings
    systemd.services.blocky.serviceConfig = {
      LoadCredential =
        (lib.optionals (cfg.certFile != null) [
          "cert.pem:${cfg.certFile}"
        ])
        ++ (lib.optionals (cfg.keyFile != null) [
          "key.pem:${cfg.keyFile}"
        ]);
    };

    services.blocky = {
      enable = cfg.enable;
      settings = blockySettings;
    };
  };
}
