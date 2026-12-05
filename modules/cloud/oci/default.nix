# OCI readiness for a NixOS compute instance.
#
# Each cloud provider gets its own directory under ../../, so every OCI option
# lives here and nothing OCI-specific leaks into the cloud category itself.
# This file is the Oracle Cloud Agent only; ./bastion.nix is the Bastion part
# and ./oracle-cloud-agent.nix is the package.
#
# OCI ships no agent for NixOS and nixpkgs has no oracle-cloud-agent package,
# so this module provides one and runs it:
#
#   1. packages oracle-cloud-agent (official Oracle snap, repackaged without
#      snapd — see ./oracle-cloud-agent.nix),
#   2. runs it as a systemd service with `-agent-config`,
#   3. mirrors the plugin binaries into /var/lib (read-write) because the agent
#      applies file capabilities to the plugin binaries themselves.
#
# This file is agent-only and knows nothing about Bastion. The sshd hardening,
# target users and durable client keys that OCI Bastion managed SSH sessions
# need live in ./bastion.nix behind my.system.cloud.oci.bastion.enable, so a
# non-bastion agent install does not get sshd reconfigured.
#
# Gate: everything below needs my.system.cloud.oci.enable, which is off by
# default. Enabling the Bastion plugin on the instance is an OCI control plane
# action this module cannot perform; see ../../../docs/oci-bastion-nixos.md.

{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.my.system.cloud.oci;
  # Default package, kept out of `cfg` so the `agentPackage` option can
  # default to it without a self-reference cycle.
  defaultAgentPackage = pkgs.callPackage ./oracle-cloud-agent.nix { };

  # writable mirror of plugin binaries: the agent setcap's them at startup,
  # which the read-only Nix store forbids.
  pluginDir = "/var/lib/oracle-cloud-agent/plugins";
  logDir = "/var/log/oracle-cloud-agent";
  # go-plugin handshake: the agent points each plugin at <statedir>/tmp and the
  # plugin creates its unix socket there. The directory is not created by
  # anything, so without it every plugin dies with
  # "open /var/lib/oracle-cloud-agent/tmp/pluginNNN: no such file or directory".
  pluginTmpDir = "/var/lib/oracle-cloud-agent/tmp";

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

  # bastion.nix asks for the plugin; the agent must actually run it, and the
  # list has to keep its order/dedup behaviour regardless of where it came from.
  plugins = lib.unique (cfg.plugins ++ lib.optional cfg.bastion.enable "bastions");

  # Upstream plugin configs with top-level keys overridden. Top-level keys in
  # these YAMLs are unindented, so anchoring on `^key:` rewrites exactly the
  # value we mean and leaves every comment and nested block byte-for-byte. Done
  # in a derivation rather than at eval: reading the package's config.yml with
  # builtins.readFile would make this an import-from-derivation.
  sedEscape = lib.replaceStrings [ "\\" "&" "|" ] [ "\\\\" "\\&" "\\|" ];
  pluginConfigDir = pkgs.runCommand "oracle-cloud-agent-plugin-config" { } (
    "mkdir -p $out\n"
    + lib.concatStringsSep "\n" (
      map (
        p:
        ''
          install -Dm444 ${cfg.agentPackage}/share/oracle-cloud-agent/plugins/${p}/config.yml $out/${p}/config.yml
        ''
        + lib.concatStringsSep "\n" (
          lib.mapAttrsToList (
            k: v:
            "sed -i -E 's|^${sedEscape k}:.*|${sedEscape k}: ${sedEscape (toString v)}|' $out/${p}/config.yml"
          ) (cfg.pluginConfig.${p} or { })
        )
      ) plugins
    )
  );

  # systemd-level caps, only for keys actually set, so an untouched unit keeps
  # upstream defaults.
  resourceLimits =
    lib.optionalAttrs (cfg.cpuQuota != null) { CPUQuota = cfg.cpuQuota; }
    // lib.optionalAttrs (cfg.memoryMax != null) { MemoryMax = cfg.memoryMax; }
    // lib.optionalAttrs (cfg.nice != null) { Nice = cfg.nice; }
    // lib.optionalAttrs (cfg.oomScoreAdjust != null) { OOMScoreAdjust = cfg.oomScoreAdjust; };

  agentYml =
    lib.concatStringsSep "\n" (
      [
        "logDir: \"${logDir}\""
        "agentHardStopInterval: \"${cfg.agentHardStopInterval}\""
        "pluginHardStopInterval: \"${cfg.pluginHardStopInterval}\""
        "pluginHealthCheckInterval: \"${cfg.healthCheckInterval}\""
        "logAllResources: false"
        "plugins:"
      ]
      ++ lib.concatMap pluginYml plugins
    )
    + "\n";
in
{
  imports = [ ./bastion.nix ];

  options.my.system.cloud.oci = {
    enable = lib.mkEnableOption ''
      Run Oracle Cloud Agent on this OCI instance. Requires OCI-side VCN egress
      (service gateway / internet gateway / NAT gateway plus route rule) and
      IMDS reachability; see docs/oci-bastion-nixos.md.
    '';
    plugins = lib.mkOption {
      type = lib.types.listOf (
        lib.types.enum [
          "gomon"
          "bastions"
          "unifiedmonitoring"
          "oci-blockautoconfig"
          "oci-vulnerabilityscan"
          "oci-wlp"
          "oci-osmh"
        ]
      );
      default = [ "gomon" ] ++ lib.optional config.my.system.cloud.oci.bastion.enable "bastions";
      example = [
        "gomon"
        "bastions"
      ];
      description = ''
        Oracle Cloud Agent plugins to run. Enabling
        my.system.cloud.oci.bastion adds `bastions` automatically.
        unifiedmonitoring crashes on NixOS because its binary hardcodes an OS
        allowlist, so it is never a default.
      '';
    };
    agentPackage = lib.mkOption {
      type = lib.types.package;
      default = defaultAgentPackage;
      description = ''
        oracle-cloud-agent package to run. Override to bump the snap pin.
      '';
    };
    healthCheckInterval = lib.mkOption {
      type = lib.types.str;
      default = "10m";
      example = "30m";
      description = ''
        How often the agent health-checks its plugins (`pluginHealthCheckInterval`
        in agent.yml). Raising it cuts wakeups and restarts; the cost is that a
        crashed plugin is noticed later.
      '';
    };
    agentHardStopInterval = lib.mkOption {
      type = lib.types.str;
      default = "25s";
      description = "Grace period before the agent force-stops itself on shutdown (`agentHardStopInterval`).";
    };
    pluginHardStopInterval = lib.mkOption {
      type = lib.types.str;
      default = "20s";
      description = "Grace period before the agent force-stops a plugin (`pluginHardStopInterval`).";
    };
    pluginConfig = lib.mkOption {
      type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
      default = { };
      example = {
        gomon.telemetryInterval = "60s";
        gomon.telemetryBatchSize = "1";
      };
      description = ''
        Top-level key overrides layered onto the config.yml the package ships,
        keyed `<plugin>.<key> = "<yaml scalar>"`. The knobs that matter for load
        are `gomon.telemetryInterval` (metrics sampling, 10s upstream) and
        `telemetryBatchSize` (samples per upload, 6 upstream) for the metrics
        plugin, and `bastions.controlPlaneCadence` (10 x 60s upstream). Only
        top-level keys are rewritten; comments and nested blocks keep upstream
        values. Keys a plugin does not know are harmlessly ignored.
      '';
    };
    cpuQuota = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "20%";
      description = ''
        systemd CPUQuota for the agent and its plugins, e.g. `"20%"` for a fifth
        of one core. null leaves the unit uncapped. This is a cgroup ceiling: it
        throttles rather than making the agent poll less often, so slow the
        `pluginConfig` cadences first and use this as a backstop.
      '';
    };
    memoryMax = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "256M";
      description = "systemd MemoryMax for the agent. null leaves the unit uncapped.";
    };
    nice = lib.mkOption {
      type = lib.types.nullOr lib.types.int;
      default = null;
      example = 10;
      description = "systemd Nice for the agent, -20..19. Higher means the scheduler prefers everything else on the box.";
    };
    oomScoreAdjust = lib.mkOption {
      type = lib.types.nullOr lib.types.int;
      default = null;
      example = 500;
      description = "systemd OOMScoreAdjust, -1000..1000. Positive values make this the first process the OOM killer takes.";
    };
    restartSec = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 15;
      description = "Seconds to wait before restarting a failed agent (`RestartSec`). Raise it where a plugin that cannot register would otherwise churn every few seconds.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Plugin configs: package defaults with my.system.cloud.oci.pluginConfig applied.
    environment.etc = {
      "oracle-cloud-agent/agent.yml".text = agentYml;
    }
    // builtins.listToAttrs (
      map (p: {
        name = "oracle-cloud-agent/plugins/${p}/config.yml";
        value = {
          source = "${pluginConfigDir}/${p}/config.yml";
        };
      }) plugins
    );

    systemd.services.oracle-cloud-agent = {
      description = "Oracle Cloud Agent (OCI instance management daemon)";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gnused
        pkgs.openssh
        pkgs.shadow
        pkgs.procps
        pkgs.util-linux
        pkgs.findutils
        pkgs.gawk
        pkgs.libcap
      ];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${cfg.agentPackage}/bin/oracle-cloud-agent -agent-config /etc/oracle-cloud-agent/agent.yml";
        # systemd must create the working directory before ExecStartPre, so the
        # chdir cannot fail on a fresh instance with an empty /var/lib.
        StateDirectory = "oracle-cloud-agent";
        WorkingDirectory = "/var/lib/oracle-cloud-agent";
        Restart = "always";
        RestartSec = cfg.restartSec;
      }
      // resourceLimits
      // {
        # Plugins write into arbitrary users' ~/.ssh and setcap themselves, so
        # run as root; plugins drop privileges where applicable.
        User = "root";
        Group = "root";
        # ProtectHome=true would break session-key injection into homes.
        ProtectHome = false;
        # The agent applies file capabilities to plugins at startup; allow it.
        AmbientCapabilities = [
          "CAP_DAC_OVERRIDE"
          "CAP_SETFCAP"
          "CAP_SETUID"
          "CAP_SETGID"
          "CAP_CHOWN"
        ];
        CapabilityBoundingSet = [
          "CAP_DAC_OVERRIDE"
          "CAP_SETFCAP"
          "CAP_SETUID"
          "CAP_SETGID"
          "CAP_CHOWN"
        ];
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
        mkdir -p ${pluginDir} ${pluginTmpDir}
        chmod 0700 ${pluginTmpDir}
        for p in ${lib.escapeShellArgs plugins}; do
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
