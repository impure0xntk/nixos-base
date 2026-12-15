{ config, lib, pkgs, ... }:
let
  mgmt = config.my.system.management;
  # TailGuard runs on agent or manager: pick the selected role so the
  # same vpn.tailguard wiring works on both. default.nix asserts the
  # two roles are mutually exclusive, so at most one is enabled.
  cfg =
    if mgmt.agent.enable then
      mgmt.agent
    else if mgmt.manager.enable then
      mgmt.manager
    else
      mgmt.agent;
  cfgVpn = cfg.vpn;
  cfgTg = cfgVpn.tailguard;
  # Lazy so evaluation without the nix-pkgs overlay (standalone
  # nixos-base checks pin an older nix-pkgs) does not fail when the
  # tailguard units are disabled.
  tgPkg = pkgs.my.tailguard or (throw "pkgs.my.tailguard is missing; apply the nix-pkgs overlay");

  # Keys from *File options are inlined into the runtime copy at unit
  # start: wg-quick only accepts inline values, so tailguard-run
  # reads each key file and prints it into the conf (mode 0600). A
  # *File path doubles as the trigger: wg-quick rejects the file
  # itself, so it never reaches the conf.
  tgPrivKeyFile = cfgVpn.privateKeyFile or null;
  tgWgConfDir = "/run/tailguard/wireguard";
  tgPskFiles = lib.filter (e: e.path != null)
    (lib.imap0 (i: p: { name = toString i; path = p.presharedKeyFile or null; }) cfgVpn.peers);
  tgStateDir = "/var/lib/tailguard";
  tgSocketDir = "/run/tailguard";

  wgPeersRendered = lib.imap0 (i: p: ''
    [Peer]
    PublicKey = ${p.publicKey}
    ${lib.optionalString (p ? presharedKey) "PresharedKey = ${p.presharedKey}"}
    ${lib.optionalString (p ? presharedKeyFile) "# PresharedKey (from ${p.presharedKeyFile} inlined by tailguard-run)"}
    AllowedIPs = ${lib.concatStringsSep "," (p.allowedIPs or [ ])}
    ${lib.optionalString (p ? endpoint) "Endpoint = ${p.endpoint}"}
    ${lib.optionalString (p ? persistentKeepalive) "PersistentKeepalive = ${toString p.persistentKeepalive}"}
  '') cfgVpn.peers;

  # Client-mode WireGuard config consumed by tailguard's wg-quick up.
  # wg-quick (wg addconf) only accepts inline PrivateKey/PresharedKey
  # values, not *File paths ("Line unrecognized"), so any *File keys the
  # caller set are resolved into the runtime copy by tailguard-run
  # instead (see tgExecStart). The store copy therefore carries no key
  # material unless the caller passed inline keys; prefer
  # privateKeyFile / presharedKeyFile which stay as paths.
  tgWgConf = pkgs.writeText "tailguard-wg0.conf" ''
    [Interface]
    ${lib.optionalString (cfgVpn ? privateKey) "PrivateKey = ${cfgVpn.privateKey}"}
    ${lib.optionalString (cfgVpn ? privateKeyFile) "# PrivateKey (from ${cfgVpn.privateKeyFile} inlined by tailguard-run)"}
    Address = ${cfgVpn.address}
    ${lib.optionalString (cfgVpn ? port && cfgVpn.port != null) "ListenPort = ${toString cfgVpn.port}"}
    MTU = ${toString cfgVpn.mtu}
    ${lib.optionalString (cfgVpn.dnsServers != [ ]) "DNS = ${lib.concatStringsSep "," cfgVpn.dnsServers}"}
    ${lib.concatStringsSep "\n" wgPeersRendered}
  '';

  tgEnv = {
    WG_DEVICE = cfgTg.wireguardDevice;
    WG_ISOLATE_PEERS = if cfgTg.isolatePeers then "1" else "0";
    TG_EXPOSE_HOST = if cfgTg.exposeHost then "1" else "0";
    TG_CLIENT_MODE = if cfgTg.clientMode then "1" else "0";
    TS_DEVICE = cfgTg.tailscaleDevice;
    TS_PORT = toString cfgTg.tailscalePort;
  }
  // lib.optionalAttrs (cfgTg.webuiPort != null) {
    TG_WEBUI_PORT = toString cfgTg.webuiPort;
  }
  // lib.optionalAttrs (cfgTg.nameservers != [ ]) {
    TG_NAMESERVERS = lib.concatStringsSep ", " cfgTg.nameservers;
  }
  // lib.optionalAttrs (cfgTg.authKeyFile != null) {
    TS_AUTHKEY = "file:${cfgTg.authKeyFile}";
  }
  // lib.optionalAttrs (cfgTg.hostname != null) {
    TS_HOSTNAME = cfgTg.hostname;
  }
  // lib.optionalAttrs (cfgTg.loginServer != null) {
    TS_LOGIN_SERVER = cfgTg.loginServer;
  }
  // lib.optionalAttrs (cfgTg.destIp != [ ]) {
    TS_DEST_IP = lib.concatStringsSep "," cfgTg.destIp;
  }
  // lib.optionalAttrs (cfgTg.routes != null) {
    TS_ROUTES = lib.concatStringsSep "," cfgTg.routes;
  }
  // lib.optionalAttrs (cfgTg.exitNode != null) {
    TS_EXIT_NODE = cfgTg.exitNode;
  }
  // cfgTg.extraEnv;

  # Main service script, health loop body and reresolve wrapper live
  # next to this module; the nix-pkgs tailguard package only ships the
  # patched tailscale/containerboot and tgdaemon binaries. The script
  # bodies are @...@-substituted here so every runtime path is absolute
  # (the derivation wrapper previously supplied them via PATH).
  # replaceVars output is mode 0444, so make the executed copies
  # mode 0555; the healthcheck runs via the entrypoint background
  # loop, the others via shell wrappers below.
  mkExecutable = drv:
    drv.overrideAttrs (_: {
      postInstall = ''
        install -m 0555 "$out" "$out.executable"
        mv "$out.executable" "$out"
      '';
    });
  tgHealthcheckFile = mkExecutable (pkgs.replaceVars ./healthcheck.sh {
    tgStateDir = tgStateDir;
    curl = lib.getExe pkgs.curl;
    coreutils = "${pkgs.coreutils}";
    sh = lib.getExe pkgs.bash;
  });

  tgEntrypointFile = mkExecutable (pkgs.replaceVars ./entrypoint.sh {
    tgStateDir = tgStateDir;
    tgWgConfDir = tgWgConfDir;
    tgSocketDir = tgSocketDir;
    wgQuick = "${pkgs.wireguard-tools}/bin/wg-quick";
    wg = "${pkgs.wireguard-tools}/bin/wg";
    ipcalc = lib.getExe pkgs.ipcalc;
    grep = lib.getExe pkgs.gnugrep;
    gnused = "${pkgs.gnused}";
    coreutils = "${pkgs.coreutils}";
    tailscale = "${tgPkg}/bin/tailscale";
    tgdaemonWebui = "${tgPkg}/bin/tgdaemon-webui";
    containerboot = "${tgPkg}/bin/containerboot";
    healthcheck = tgHealthcheckFile;
  });

  tgEntrypoint = pkgs.writeShellScriptBin "tailguard-entrypoint" ''
    exec ${tgEntrypointFile} "$@"
  '';

  # reresolve-dns.sh from wireguard-tools contrib (same rev as the
  # nix-pkgs package previously fetched for the wrapper). Upstream is
  # bash (#!/bin/bash does not exist on NixOS) and calls bare `wg`,
  # so run it through the absolute bash path and keep PATH in the
  # wrapper service; keep the body verbatim via replaceVars (0555).
  wgToolsSrc = pkgs.fetchFromGitHub {
    owner = "WireGuard";
    repo = "wireguard-tools";
    rev = "v1.0.20260223";
    hash = "sha256-jOFEE9CcCjU52nPO/+ib72rqki7H1qkIinv7Z8yWQBA=";
  };

  tgReresolveDnsContent = pkgs.replaceVars "${wgToolsSrc}/contrib/reresolve-dns/reresolve-dns.sh" { };
  tgReresolveDns = pkgs.writeShellScriptBin "tailguard-reresolve-dns-inner" ''
    exec ${lib.getExe pkgs.bash} ${tgReresolveDnsContent} "$@"
  '';

  tgReresolveFile = mkExecutable (pkgs.replaceVars ./reresolve.sh {
    tgWgConfDir = tgWgConfDir;
    reresolveDns = lib.getExe tgReresolveDns;
  });

  tgReresolve = pkgs.writeShellScriptBin "tailguard-reresolve" ''
    exec ${tgReresolveFile} "$@"
  '';

  tgExecStart = pkgs.writeShellScriptBin "tailguard-run" ''
    set -eu
    install -d -m 0700 ${tgWgConfDir} ${tgSocketDir}
    wg_conf="${tgWgConfDir}/${cfgTg.wireguardDevice}.conf"
    install -m 0600 ${tgWgConf} "$wg_conf"
    # Inline the *File keys: wg-quick only accepts PrivateKey/PresharedKey
    # values, so each key file is read into the runtime copy (mode 0600).
    # Each placeholder comment in the store copy is replaced by the real
    # key line; inline keys already rendered by the module are untouched.
    ${lib.optionalString (tgPrivKeyFile != null) ''
      priv_key="$(cat ${tgPrivKeyFile})"
      ${pkgs.gnused}/bin/sed -i "s|^# PrivateKey (from .* inlined by tailguard-run)$|PrivateKey = $priv_key|" "$wg_conf"
    ''}
    ${lib.concatMapStringsSep "\n" (e: ''
      psk_${e.name}="$(cat ${e.path})"
      ${pkgs.gnused}/bin/sed -i "s|^# PresharedKey (from .* inlined by tailguard-run)$|PresharedKey = $psk_${e.name}|" "$wg_conf"
    '') tgPskFiles}
    exec ${lib.getExe tgEntrypoint} "$@"
  '';

  # Network adjustments formerly in the derivation entrypoint.
  # They need values that only exist after wg-quick up (listen port,
  # fwmark), so they run as tailguard-network.service ordered after
  # tailguard.service instead of ExecStartPre. Idempotent: existing
  # chains/rules are reused, missing ones are created.
  # The script bodies live in this directory (network.sh /
  # destip.sh); the nix values below are @...@ substitutions
  # and every tool is referenced by absolute path.
  tgNetScriptFile = mkExecutable (pkgs.replaceVars ./network.sh {
    tgWireguardDevice = cfgTg.wireguardDevice;
    tgTailscaleDevice = cfgTg.tailscaleDevice;
    tgIsolatePeers = if cfgTg.isolatePeers then "1" else "0";
    tgExposeHost = if cfgTg.exposeHost then "1" else "0";
    tgWebuiPort = lib.optionalString (cfgTg.webuiPort != null) (toString cfgTg.webuiPort);
    tgNameservers = lib.concatStringsSep ", " cfgTg.nameservers;
    iproute2 = "${pkgs.iproute2}";
    iptables = "${pkgs.iptables}";
    ethtool = "${pkgs.ethtool}";
    openresolv = "${pkgs.openresolv}";
    wireguardTools = "${pkgs.wireguard-tools}";
    ipcalc = lib.getExe pkgs.ipcalc;
    coreutils = "${pkgs.coreutils}";
    gnused = "${pkgs.gnused}";
    gnugrep = "${pkgs.gnugrep}";
  });

  tgNetScript = pkgs.writeShellScriptBin "tailguard-network" ''
    exec ${tgNetScriptFile} "$@"
  '';

  tgDestIpScriptFile = mkExecutable (pkgs.replaceVars ./destip.sh {
    tgSocketPath = "${tgSocketDir}/tailscale.sock";
    tgDestIps = lib.concatStringsSep "," cfgTg.destIp;
    tailscale = "${tgPkg}/bin/tailscale";
    ipcalc = lib.getExe pkgs.ipcalc;
    iptables = lib.getExe pkgs.iptables;
    ip6tables = "${pkgs.iptables}/bin/ip6tables";
    coreutils = "${pkgs.coreutils}";
    gnused = "${pkgs.gnused}";
  });

  tgDestIpScript = pkgs.writeShellScriptBin "tailguard-destip" ''
    exec ${tgDestIpScriptFile} "$@"
  '';
in
{
  config = lib.mkIf (cfg.enable && cfgVpn.enable && cfgTg.enable) {
    boot.kernelModules = [ "wireguard" ];

    networking.firewall.allowedUDPPorts = [ cfgTg.tailscalePort ];

    # wg-quick (invoked by entrypoint.sh) resolves wg/ip/resolvconf
    # from PATH, so wireguard-tools must be installed even though
    # networking.wireguard.enable stays false (tailguard owns wg0).
    environment.systemPackages = [ tgPkg pkgs.wireguard-tools ];

    systemd = {
      # RuntimeDirectory (tailguard + tailguard/wireguard) creates
      # the run dirs before the namespace bind; tmpfiles only seeds
      # the state dir here so boot does not race tmpfiles.service.
      tmpfiles.rules = [
        "d ${tgStateDir} 0700 root root -"
      ];
      services = {
        tailguard = {
          description = "TailGuard (WireGuard to Tailscale bridge)";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          environment = tgEnv;
          serviceConfig = {
            ExecStart = lib.getExe tgExecStart;
            Restart = "on-failure";
            RestartSec = 5;
            SupplementaryGroups = [ "keys" ];
            # tailguard needs NET_ADMIN, /dev/net/tun and raw iptables access.
            # No DeviceAllow: WSL has no /dev/net/tun; adding it makes
            # systemd fail the unit with 226/NAMESPACE. tailscaled falls
            # back to userspace networking when the TUN device is absent.
            AmbientCapabilities = [ "CAP_NET_ADMIN" "CAP_NET_RAW" ];
            CapabilityBoundingSet = [ "CAP_NET_ADMIN" "CAP_NET_RAW" ];
            # wg-quick / resolvconf / iptables write outside the Nix store.
            # Every path must exist at unit start: systemd creates
            # StateDirectory/RuntimeDirectory and the tmpfiles rules
            # above; a missing ReadWritePath fails with 226/NAMESPACE.
            # Runtime copy carries the inlined PrivateKey/PresharedKey values,
            # so the key files themselves must be readable by the service
            # user (sops-nix secrets live under the keys group).
            # No ReadPaths key exists: systemd.exec makes key files
            # readable via BindReadOnlyPaths (parent dirs via
            # ReadOnlyPaths). A missing bind target fails the unit
            # with 226/NAMESPACE, hence the prefix form below.
            BindReadOnlyPaths = lib.optional (tgPrivKeyFile != null) tgPrivKeyFile
              ++ lib.map (e: e.path) tgPskFiles;
            ReadWritePaths = [
              tgStateDir
              tgWgConfDir
              tgSocketDir
              "/etc/resolv.conf"
            ];
            StateDirectory = "tailguard";
            # systemd creates RuntimeDirectory (and parents) before the
            # mount namespace bind, so nested dirs must be declared
            # here; tmpfiles alone races unit start (226 on VM boot).
            RuntimeDirectory = [ "tailguard" "tailguard/wireguard" ];
            RuntimeDirectoryMode = "0700";
          };
        };
        tailguard-network = {
          description = "TailGuard network adjustments (iptables/ethtool/resolvconf)";
          after = [ "tailguard.service" ];
          requires = [ "tailguard.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = lib.getExe tgNetScript;
            AmbientCapabilities = [ "CAP_NET_ADMIN" "CAP_NET_RAW" ];
            CapabilityBoundingSet = [ "CAP_NET_ADMIN" "CAP_NET_RAW" ];
          };
        };
        tailguard-destip = {
          description = "TailGuard TS_DEST_IP DNAT rules";
          after = [ "tailguard.service" "tailguard-network.service" ];
          requires = [ "tailguard.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = lib.getExe tgDestIpScript;
            AmbientCapabilities = [ "CAP_NET_ADMIN" "CAP_NET_RAW" ];
            CapabilityBoundingSet = [ "CAP_NET_ADMIN" "CAP_NET_RAW" ];
          };
        };
        tailguard-reresolve = {
          description = "Re-resolve WireGuard DNS endpoints";
          environment = tgEnv;
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${lib.getExe tgReresolve} ${cfgTg.wireguardDevice}";
            # Upstream reresolve-dns.sh calls bare `wg`.
            Environment = "PATH=${lib.makeBinPath [ pkgs.wireguard-tools ]}";
            SupplementaryGroups = [ "keys" ];
            AmbientCapabilities = [ "CAP_NET_ADMIN" ];
            CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
          };
        };
      };
      timers.tailguard-reresolve = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2min";
          OnUnitActiveSec = "1min";
          Unit = "tailguard-reresolve.service";
        };
      };
    };
  };
}
