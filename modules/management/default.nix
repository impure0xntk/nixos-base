{ config, lib, ... }:
let
  cfg = config.my.system.management;
  cfgManager = cfg.manager;
  cfgAgent = cfg.agent;

  tailguardOption = {
    enable = lib.mkEnableOption "Whether to enable TailGuard (WireGuard to Tailscale bridge)";
    wireguardDevice = lib.mkOption {
      type = lib.types.str;
      default = "wg0";
      description = "WireGuard device name managed by TailGuard.";
    };
    tailscaleDevice = lib.mkOption {
      type = lib.types.str;
      default = "tailscale0";
      description = "Tailscale TUN device name.";
    };
    tailscalePort = lib.mkOption {
      type = lib.types.port;
      default = 41641;
      description = "UDP port tailscaled listens on.";
    };
    clientMode = lib.mkEnableOption "Whether to run Tailscale in client mode";
    exposeHost = lib.mkEnableOption "Whether to expose this host to Tailscale and WireGuard peers";
    isolatePeers = lib.mkEnableOption "Whether to isolate WireGuard peers from each other";
    webuiPort = lib.mkOption {
      type = lib.types.nullOr lib.types.port;
      default = null;
      description = "TCP port for the TailGuard status web UI. Null disables it.";
    };
    nameservers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Fallback nameservers for WireGuard peer hostnames.";
    };
    authKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Path to a file containing the Tailscale auth key. Null enables interactive login.";
    };
    hostname = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Tailscale hostname for this node.";
    };
    loginServer = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Custom Tailscale login server URL.";
    };
    destIp = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Destination IPs that Tailscale traffic to this node is forwarded to.";
    };
    routes = lib.mkOption {
      type = lib.types.nullOr (lib.types.listOf lib.types.str);
      default = null;
      description = "Subnet routes to advertise on Tailscale. Null auto-detects from WireGuard AllowedIPs.";
    };
    exitNode = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Exit node to use (client mode only).";
    };
    extraEnv = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Extra environment variables passed through to TailGuard.";
    };
  };

  vpnOption = {
    enable = lib.mkEnableOption "Whether to enable VPN settings";
    address = lib.mkOption {
      type = lib.types.str;
      default = "10.0.0.1/24";
      description = "VPN address of the agent";
    };
    port = lib.mkOption {
      type = lib.types.int;
      default = 51820;
      description = "VPN port of the agent";
    };
    allowedTCPPorts = lib.mkOption {
      type = lib.types.listOf lib.types.int;
      default = [ ];
      description = "Allowed TCP ports through the VPN interface";
    };
    mtu = lib.mkOption {
      type = lib.types.int;
      default = 1420;
      description = "MTU for WireGuard interface";
    };
    dnsServers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "DNS servers to use over the VPN";
    };
    privateKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/wireguard/private.key";
      description = "Private key file for WireGuard";
    };
    peers = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      description = "VPN peer configuration";
      default = [];
      example = [
        {
          publicKey = ".....";
          allowedIPs = [ "192.168.0.1/32" ];
        }
      ];
    };
    tailguard = tailguardOption;
  };
in
{
  options.my.system.management = {
    manager = {
      enable = lib.mkEnableOption "Whether to enable manager settings";
      enableCrossCompile = lib.mkEnableOption "Whether to enable cross compile settings for building agent binaries for ARM architecture.";
      ssh = {
        user = lib.mkOption {
          type = lib.types.str;
          default = config.my.system.users.adminUser;
          description = "SSH user to connect agent";
        };
        portForwarding = lib.mkOption {
          type = lib.types.listOf lib.types.attrs;
          example = [
            {
              local = 8080;
              remote = "192.168.0.1:80";
            }
          ];
          default = [ ];
        };
      };
      vpn = vpnOption;
      agents = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        example = [
          {
            address = "172.20.10.1";
            hostname = "test-host";
          }
        ];
        default = [ ];
      };
    };
    agent = {
      enable = lib.mkEnableOption "Whether to enable agent settings";
      ssh = {
        user = lib.mkOption {
          type = lib.types.str;
          default = config.my.system.users.adminUser;
          description = "SSH user to connect agent";
        };
        pubKeys = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Pubkey";
        };
        port = lib.mkOption {
          type = lib.types.int;
          default = 20022; # Change SSH port to avoid automated attacks.
          description = "SSH server port for manager access.";
        };
      };
      vpn = vpnOption;
    };
  };
  config = {
    assertions = [
      {
        assertion = (!cfgManager.enable && !cfgAgent.enable) || (cfgManager.enable != cfgAgent.enable);
        message = "my.system.management.{manager,agent} are exclusive.";
      }
    ];
  };

  imports = [
    ./manager.nix
    ./agent.nix
    ./tailguard
  ];
}
