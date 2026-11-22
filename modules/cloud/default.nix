# Oracle Cloud Agent + OCI Bastion readiness for a NixOS compute instance.
#
# OCI Bastion managed SSH sessions require the target instance to run the
# Oracle Cloud Agent with its Bastion plugin enabled and running. Stock NixOS
# OCI images ship neither. This module wires the agent up:
#
#   1. packages oracle-cloud-agent (official Oracle snap, repackaged without
#      snapd — see ./oracle-cloud-agent.nix),
#   2. runs it as a systemd service with `-agent-config`,
#   3. mirrors the plugin binaries into /var/lib (read-write) because the
#      agent applies CAP_DAC_OVERRIDE to the bastions plugin itself,
#   4. hardens sshd for bastion use (pubkey only, %h/.ssh/authorized_keys
#      writable so the agent can inject session keys),
#   5. accepts durable bastion client keys declaratively per target user so
#      port-forwarding sessions keep working even when the agent cannot run.
#
# Everything is gated behind my.system.cloud.oci.enable and off by default.
# The Bastion plugin itself must still be enabled for the instance through OCI
# (`oci compute instance update --agent-config ...`) — that is an OCI control
# plane action this module cannot perform; see docs/oci-bastion-nixos.md.

{ config, lib, pkgs, ... }:

let
  cfg = config.my.system.cloud.oci;
  # Default package, kept out of `cfg` so the `agentPackage` option can
  # default to it without a self-reference cycle.
  defaultAgentPackage = pkgs.callPackage ./oracle-cloud-agent.nix { };

  # writable mirror of plugin binaries: the agent setcap's the bastions
  # plugin at startup, which the read-only Nix store forbids.
  pluginDir = "/var/lib/oracle-cloud-agent/plugins";
  logDir = "/var/log/oracle-cloud-agent";

  # agent.yml with exec paths pointing at the writable mirror. Built line by
  # line so the YAML nesting under `plugins:` is stable.
  pluginYml = p: [
    "  ${p}:"
    "    disabled: false"
    "    exec: \"${pluginDir}/${p}/${p}\""
    "    winexec: \"\""
    "    elevated: ${lib.boolToString (lib.elem p [ "oci-osmh" ])}"
    "    args: []"
    "    resourceConstraints:"
    "      cpu: 1"
    "      memory: 1"
  ];

  agentYml = lib.concatStringsSep "\n" (
    [
      "logDir: \"${logDir}\""
      "agentHardStopInterval: \"25s\""
      "pluginHardStopInterval: \"20s\""
      "pluginHealthCheckInterval: \"10m\""
      "logAllResources: false"
      "plugins:"
    ]
    ++ lib.concatMap pluginYml cfg.plugins
  ) + "\n";
in
{
  options.my.system.cloud.oci = {
    enable = lib.mkEnableOption ''
      Run Oracle Cloud Agent so OCI Bastion managed SSH sessions can reach
      this instance. Requires OCI-side VCN egress (service gateway / internet
      gateway / NAT gateway plus route rule) and the Bastion plugin enabled on
      the instance; see docs/oci-bastion-nixos.md.
    '';
    targetUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = [ "alice" ];
      description = ''
        Linux users OCI Bastion sessions may log in as. Each must exist in
        config.users.users, and their home directory is where the bastion
        plugin injects per-session keys (so keep
        services.openssh.authorizedKeysInHomedir true).
      '';
    };
    authorizedKeys = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = {};
      example = { alice = [ "ssh-ed25519 AAAAC3... bastion-client" ]; };
      description = ''
        Durable bastion client public keys, keyed by target user. They land in
        /etc/ssh/authorized_keys.d/<user> and survive nixos-rebuild, unlike
        agent-injected session keys which expire at TTL. These keys also make
        port-forwarding sessions work without the agent at all.
      '';
    };
    plugins = lib.mkOption {
      type = lib.types.listOf (lib.types.enum [ "gomon" "bastions" "unifiedmonitoring" "oci-blockautoconfig" "oci-vulnerabilityscan" "oci-wlp" "oci-osmh" ]);
      default = [ "gomon" "bastions" ];
      example = [ "gomon" "bastions" ];
      description = ''
        Oracle Cloud Agent plugins to run. Only gomon and bastions are
        needed for bastion access; unifiedmonitoring crashes on NixOS because
        its binary hardcodes an OS allowlist.
      '';
    };
    agentPackage = lib.mkOption {
      type = lib.types.package;
      default = defaultAgentPackage;
      description = ''
        oracle-cloud-agent package to run. Override to bump the snap pin.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.all (u: builtins.hasAttr u config.users.users) cfg.targetUsers;
        message = ''
          my.system.cloud.oci.targetUsers references users missing from
          config.users.users: ${lib.concatStringsSep ", " cfg.targetUsers}.
        '';
      }
      {
        assertion = config.services.openssh.authorizedKeysInHomedir;
        message = "services.openssh.authorizedKeysInHomedir must stay true: the bastion plugin writes session keys into %h/.ssh/authorized_keys.";
      }
    ];

    # sshd must accept pubkey logins with per-user writable authorized_keys so
    # the bastion plugin can inject session keys at runtime.
    services.openssh = {
      enable = true;
      authorizedKeysInHomedir = true;
      ports = [ 22 ];
      openFirewall = lib.mkDefault true;
      settings = {
        PasswordAuthentication = lib.mkDefault false;
        KbdInteractiveAuthentication = lib.mkDefault false;
        PubkeyAuthentication = lib.mkDefault true;
      };
    };

    # Durable bastion client keys per user: /etc/ssh/authorized_keys.d/<user>.
    users.users = lib.mapAttrs (u: keys: {
      isNormalUser = true;
      openssh.authorizedKeys.keys = keys;
    }) cfg.authorizedKeys;

    # Plugin configs shipped with the package (stubs where the snap has none).
    environment.etc = {
      "oracle-cloud-agent/agent.yml".text = agentYml;
    } // builtins.listToAttrs (map (p: {
      name = "oracle-cloud-agent/plugins/${p}/config.yml";
      value = { source = "${cfg.agentPackage}/share/oracle-cloud-agent/plugins/${p}/config.yml"; };
    }) cfg.plugins);

    systemd.services.oracle-cloud-agent = {
      description = "Oracle Cloud Agent (OCI instance management daemon)";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [
        pkgs.coreutils pkgs.gnugrep pkgs.gnused pkgs.openssh pkgs.shadow
        pkgs.procps pkgs.util-linux pkgs.findutils pkgs.gawk pkgs.libcap
      ];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${cfg.agentPackage}/bin/oracle-cloud-agent -agent-config /etc/oracle-cloud-agent/agent.yml";
        # systemd must create the working directory before ExecStartPre, so the
        # chdir cannot fail on a fresh instance with an empty /var/lib.
        StateDirectory = "oracle-cloud-agent";
        WorkingDirectory = "/var/lib/oracle-cloud-agent";
        Restart = "always";
        RestartSec = 15;
        # The bastions plugin writes into arbitrary users' ~/.ssh, so run as
        # root; the plugin drops privileges itself where applicable.
        User = "root";
        Group = "root";
        # ProtectHome=true would break session-key injection into homes.
        ProtectHome = false;
        # The agent applies file capabilities to plugins at startup; allow it.
        AmbientCapabilities = [ "CAP_DAC_OVERRIDE" "CAP_SETFCAP" "CAP_SETUID" "CAP_SETGID" "CAP_CHOWN" ];
        CapabilityBoundingSet = [ "CAP_DAC_OVERRIDE" "CAP_SETFCAP" "CAP_SETUID" "CAP_SETGID" "CAP_CHOWN" ];
        # Systemd hardening features
        LockPersonality = true;
        RemoveIPC = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectHostname = true;
        ProtectClock = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        ProtectKernelLogs = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        SystemCallArchitectures = "native";
      };
      preStart = ''
        mkdir -p ${pluginDir}
        for p in ${lib.escapeShellArgs cfg.plugins}; do
          src="${cfg.agentPackage}/lib/oracle-cloud-agent/plugins/$p/$p"
          if [ ! -x "$src" ]; then
            echo "oracle-cloud-agent: plugin $p binary missing at $src" >&2
            exit 1
          fi
          install -d -m 0755 "${pluginDir}/$p"
          install -m 0755 "$src" "${pluginDir}/$p/$p"
        done
        # Directory layout plugins expect at runtime (agent.log target etc.).
        for p in gomon unifiedmonitoring oci-osmh oci-blockautoconfig oci-vulnerabilityscan oci-wlp bastions; do
          mkdir -p ${logDir}/plugins/$p
        done
      '';
    };
  };
}
