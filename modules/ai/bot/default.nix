{
  config,
  lib,
  pkgs,
  inputs,
  hermesLockFile ? null,
  ...
}:
let
  cfg = config.my.system.ai.bot;

  # Upstream nix/packages.nix never passes `version`, so the derivation
  # defaults to 0.0.0 and install-stamp.json (baseVersion) makes every
  # `requires_hermes` plugin unloadable (NousResearch/hermes-agent#144616).
  # PRs #130075/#146654 are still open, so derive the release version from
  # the pinned flake tag here and fail evaluation on a tagless pin instead
  # of stamping a placeholder.
  # `inputs.hermes-agent.ref` is always null for resolved flakes (verified:
  # attrs are rev/lastModified/outPath/...), so read `original.ref` from the
  # consumer's flake.lock (passed as hermesLockFile), as the #144616
  # downstream workaround does.
  hermesRef =
    if hermesLockFile != null && builtins.pathExists hermesLockFile then
      ((builtins.fromJSON (builtins.readFile hermesLockFile)).nodes."hermes-agent".original.ref or null)
    else
      (inputs.hermes-agent.ref or null);

  hermesVersionMatch =
    if hermesRef == null then null else builtins.match "v([0-9]+\\.[0-9]+\\.[0-9]+)" hermesRef;

  # Dependency groups resolved from the pinned hermes-agent pyproject.toml.
  # Hermes' uv2nix workspace resolves them into the sealed venv.
  hermesExtraDependencyGroups = [
    "messaging"
    "voice"
    "edge-tts"
  ];

  # Lazy fn: only fires when cfg.enable, so disabled evaluators keep working.
  mkHermesPackage =
    _:
    if hermesVersionMatch == null then
      throw "my.system.ai.bot requires inputs.hermes-agent pinned to a vX.Y.Z release tag (e.g. github:NousResearch/hermes-agent/v1.0.2), got ref=${toString hermesRef}; a tagless pin would stamp baseVersion 0.0.0 and block requires_hermes plugins"
    else
      let
        base =
          if cfg.useFullPackage then
            inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default
          else
            inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.minimal;
      in
      base.override {
        version = builtins.head hermesVersionMatch;
        extraDependencyGroups =
          if cfg.useFullPackage then [ ] else hermesExtraDependencyGroups ++ cfg.extraDependencyGroups;
      };

  hermesPkg = mkHermesPackage { };

  mcpCfg = cfg.mcp;
  subscriptionProxyCfg = cfg.subscriptionProxy;

  # Keep lazy so hosts without the gateway declared still evaluate.
  hermesAgentCfg = config.services.hermes-agent or { };
  user = hermesAgentCfg.user or null;
  group = hermesAgentCfg.group or null;
  stateDir = hermesAgentCfg.stateDir or null;
  hermesHome = "${stateDir}/.hermes";
  hermesExe = "${hermesPkg}/bin/hermes";

  # Shared Hermes runtime environment.
  hermesEnv = {
    HERMES_HOME = hermesHome;
    HOME = stateDir;
  };

  # mcp-serve needs HERMES_DEV=1 to bypass container-mode filesystem checks.
  mcpEnv = hermesEnv // {
    HERMES_DEV = "1";
  };

  # Shared systemd hardening for Hermes subprocess services.
  # Both services run as the gateway user to avoid supplementary-group
  # dependencies in systemd-nspawn user namespaces.
  hermesServiceConfig = {
    User = user;
    Group = group;

    # Preserve host UID/GID mapping in systemd-nspawn.
    PrivateUsers = false;

    # Keep files created by Hermes group-accessible.
    UMask = "0007";

    Restart = "on-failure";
    RestartSec = 5;

    # Stop child processes together with the service.
    KillMode = "control-group";

    PrivateTmp = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    NoNewPrivileges = true;

    # Hermes runtime state is stored below stateDir.
    ReadWritePaths = [ stateDir ];
  };

  # Streamable HTTP only, on /mcp. No auth key: the closed-network reverse
  # proxy is the gate, so supergateway is started without --apiKeyFile.
  # --stateful keeps one session (one child, one GET stream) instead of
  # spawning a fresh hermes per POST.
  supergatewayArgs = [
    "--stdio"
    "${hermesExe} mcp-serve"
    "--stateful"
    "--outputTransport"
    "streamableHttp"
    "--port"
    (toString mcpCfg.port)
    "--host"
    mcpCfg.host
    "--streamableHttpPath"
    "/mcp"
  ];

  mcpLauncher = pkgs.writeShellScriptBin "hermes-mcp-supergateway" ''
    export HERMES_HOME=${lib.escapeShellArg hermesHome}
    export HOME=${lib.escapeShellArg stateDir}
    exec ${lib.getExe pkgs.my.supergateway} ${lib.escapeShellArgs supergatewayArgs}
  '';

  # Launch the official Hermes Subscription Proxy.
  # HERMES_PROXY_TOKEN is injected through systemd EnvironmentFile.
  subscriptionProxyLauncher = pkgs.writeShellScriptBin "hermes-subscription-proxy" ''
    export HERMES_HOME=${lib.escapeShellArg hermesHome}
    export HOME=${lib.escapeShellArg stateDir}

    exec ${lib.escapeShellArg hermesExe} proxy start \
      --host ${lib.escapeShellArg subscriptionProxyCfg.host} \
      --port ${toString subscriptionProxyCfg.port}
  '';
in
{
  imports = [ inputs.hermes-agent.nixosModules.default ];

  options.my.system.ai.bot = {
    enable = lib.mkEnableOption "Whether to enable Hermes Agent bot.";

    settings = lib.mkOption {
      type = lib.types.attrs;
      default = { };
      description = ''
        Additional settings for Hermes Agent, merged into services.hermes-agent.
        Hermes config.yaml settings go in settings.settings.
      '';
    };

    # Extra pyproject optional-dependency groups added on top of the default
    # messaging/voice/edge-tts set.
    extraDependencyGroups = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Additional Hermes optional-dependency groups included in the sealed
        Python venv, on top of the default messaging/voice/edge-tts.
      '';
      example = [ "honcho" ];
    };

    # Full package (every optional group) instead of the minimal default.
    useFullPackage = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Use upstream's default full package instead of packages.minimal
        plus messaging/voice/edge-tts.
      '';
    };

    mcp = {
      enable = lib.mkEnableOption ''
        Expose this Hermes instance as an MCP server over HTTP.

        Runs hermes mcp-serve behind supergateway, exposing Streamable HTTP.
        The mcp-serve plugin must be present in settings.extraPlugins and
        enabled in settings.settings.
      '';

      host = lib.mkOption {
        type = lib.types.str;
        default = "localhost";
        description = "Address supergateway binds to.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 16617;
        description = "Port supergateway listens on.";
      };
    };

    subscriptionProxy = {
      enable = lib.mkEnableOption ''
        Expose Hermes subscription authentication through an
        OpenAI-compatible HTTP API.

        Runs hermes proxy start as a separate systemd service.
        OAuth credentials are shared through HERMES_HOME.
      '';

      host = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1";
        description = "Address the Hermes Subscription Proxy binds to.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 8645;
        description = "Port the Hermes Subscription Proxy listens on.";
      };

      environmentFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/run/secrets/hermes-subscription-proxy.env";
        description = ''
          Optional systemd EnvironmentFile for the Subscription Proxy.

          Use this to inject HERMES_PROXY_TOKEN without placing the token
          in the Nix store. The file should contain shell-style KEY=VALUE
          assignments, for example:

            HERMES_PROXY_TOKEN=your-secret-token

          When null, Hermes generates and persists its own proxy_token
          under HERMES_HOME.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    services.hermes-agent = {
      enable = true;
      package = mkHermesPackage { };
    }
    // cfg.settings;

    # Timeout workaround.
    systemd.services.hermes-agent.serviceConfig.TimeoutStopSec = lib.mkForce "3min";

    # MCP exposure: supergateway (stdio -> HTTP) in front of mcp-serve.
    systemd.services.hermes-mcp = lib.mkIf mcpCfg.enable {
      description = "Hermes MCP server (supergateway wrapping hermes mcp-serve)";
      wantedBy = [ "multi-user.target" ];
      after = [ "hermes-agent.service" ];
      requires = [ "hermes-agent.service" ];

      serviceConfig = hermesServiceConfig // {
        ExecStart = "${mcpLauncher}/bin/hermes-mcp-supergateway";
      };

      environment = mcpEnv // {
        # Force a deterministic PATH for hermes/supergateway.
        PATH = lib.mkForce (lib.makeBinPath [ pkgs.bash ]);
      };
    };

    # Nous Portal Subscription Proxy.
    # Runs independently from MCP while sharing Hermes OAuth state.
    systemd.services.hermes-subscription-proxy = lib.mkIf subscriptionProxyCfg.enable {
      description = "Hermes Subscription Proxy (Nous Portal)";

      wantedBy = [ "multi-user.target" ];
      after = [
        "network-online.target"
        "hermes-agent.service"
      ];
      wants = [ "network-online.target" ];
      requires = [ "hermes-agent.service" ];

      serviceConfig = hermesServiceConfig // {
        ExecStart = "${subscriptionProxyLauncher}/bin/hermes-subscription-proxy";

        # Optional secret environment file.
        # Empty list means Hermes uses its normal proxy_token handling.
        EnvironmentFile = lib.optional (
          subscriptionProxyCfg.environmentFile != null
        ) subscriptionProxyCfg.environmentFile;
      };

      environment = hermesEnv;
    };

    # No separate Hermes MCP user: both services run as the gateway user.
    # Upstream creates this user when createUser is enabled.

    # ProtectSystem=strict + ReadWritePaths=[stateDir] needs the
    # directory to exist at namespace setup; tmpfiles creates it.
    systemd.tmpfiles.rules = lib.mkIf (mcpCfg.enable || subscriptionProxyCfg.enable) [
      "d ${stateDir} 2770 ${user} ${group} -"
    ];
  };
}
