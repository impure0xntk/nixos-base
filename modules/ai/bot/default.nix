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
  # hermes's uv2nix workspace resolves them into the sealed venv, so they
  # land in the venv rather than being PYTHONPATH-injected like
  # extraPythonPackages.
  hermesExtraDependencyGroups = [
    "messaging"
    "voice"
    "edge-tts"
  ];

  # Lazy fn: only fires when cfg.enable, so disabled evaluators keep working
  # (note `callPackage`'s `packages` are also lazy).
  mkHermesPackage =
    _:
    if hermesVersionMatch == null then
      throw "my.system.ai.bot requires inputs.hermes-agent pinned to a vX.Y.Z release tag (e.g. github:NousResearch/hermes-agent/v1.0.2), got ref=${toString hermesRef}; a tagless pin would stamp baseVersion 0.0.0 and block requires_hermes plugins"
    else
      # Upstream's default package is `full` (every optional group). Start
      # from `minimal` (core deps only) and add just messaging/voice/edge-tts
      # so a default bot install does not drag in every provider, TTS engine
      # and workspace integration.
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
  # Even with mcpCfg.enable false this is referenced; keep it lazy so a
  # host without the gateway declared still evaluates against upstream defaults.
  hermesAgentCfg = config.services.hermes-agent or { };
  user = hermesAgentCfg.user or null;
  group = hermesAgentCfg.group or null;
  stateDir = hermesAgentCfg.stateDir or null;
  hermesHome = "${stateDir}/.hermes";
  hermesExe = "${hermesPkg}/bin/hermes";

  # Upstream links hermesHomeFiles into HERMES_HOME at activation,
  # The gateway writes state.db under HERMES_HOME, so mcp-serve must run
  # with the same HERMES_HOME the gateway uses, not a fresh ~/.hermes.
  mcpEnv = {
    HERMES_HOME = hermesHome;
    # hermes's get_container_exec_info() only reads
    # HERMES_HOME/.container-mode when it believes it is NOT already
    # inside a container; its detector covers docker/podman/lxc/
    # kubernetes markers but not systemd-nspawn, so inside a NixOS
    # container the read happens anyway and a PermissionError there
    # (or an unreadable plugins/ dir) aborts startup. HERMES_DEV=1
    # makes that check return None before any file access; it has no
    # other reader in hermes 1.0.2, and container routing is handled
    # by the gateway's own container.enable, not by this server.
    HERMES_DEV = "1";
    HOME = stateDir;
  };

  # Streamable HTTP only, on /mcp. No auth key: the closed-network reverse
  # proxy is the gate, so supergateway is started without --apiKeyFile.
  # --stateful keeps one session (one child, one GET stream) instead of
  # spawning a fresh hermes per POST: stateless restarts the slow child
  # every request and concurrent clients collide on request IDs. Memory
  # cost is one child per live session, reaped by the 30 min default
  # session timeout.
  # mcp-serve runs as the gateway user itself, not a side user sharing the
  # gateway group: HERMES_HOME is 2770 user:group, and a second user only
  # gets in through the group door (Group=/SupplementaryGroups=), which
  # systemd-nspawn's user-namespace id-mapping drops for container units
  # (the supplementary GID never reaches the process, so the child hermes
  # dies with EACCES on HERMES_HOME/.container-mode and plugins/ even
  # though the unit file says otherwise). Running as `user` removes the
  # group dependency entirely; the directory owner needs no group check.
  mcpUser = user;
  mcpGroup = group;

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
    # messaging/voice/edge-tts set. Each name must exist in hermes-agent's
    # pyproject.toml [project.optional-dependencies].
    extraDependencyGroups = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Additional Hermes optional dependency groups included in the sealed
        Python venv, on top of the default messaging/voice/edge-tts.
      '';
      example = [ "honcho" ];
    };

    # Full package (every optional group) instead of the minimal default.
    useFullPackage = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Use upstream's default `full` package instead of packages.minimal
        plus messaging/voice/edge-tts.
      '';
    };

    mcp = {
      enable = lib.mkEnableOption ''
        Expose this Hermes instance as an MCP server over HTTP.

        Runs `hermes mcp-serve` (the official mcp-serve plugin, stdio)
        behind supergateway, so external MCP clients can reach Hermes
        over Streamable HTTP / SSE / WS instead of spawning a local
        stdio process. The mcp-serve plugin must be present in
        settings.extraPlugins and enabled in settings.settings.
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
  };

  config = lib.mkIf cfg.enable {
    services.hermes-agent = {
      enable = true;
      # Lazy: package only forced when cfg.enable (see mkHermesPackage).
      package = mkHermesPackage { };
    }
    // cfg.settings;

    # Timeout workaround
    systemd.services.hermes-agent.serviceConfig.TimeoutStopSec = lib.mkForce "3min";

    # MCP exposure: supergateway (stdio -> HTTP) in front of `hermes mcp-serve`.
    systemd.services.hermes-mcp = lib.mkIf mcpCfg.enable {
      description = "Hermes MCP server (supergateway wrapping hermes mcp-serve)";
      wantedBy = [ "multi-user.target" ];
      after = [ "hermes-agent.service" ];
      requires = [ "hermes-agent.service" ];

      serviceConfig = {
        ExecStart = "${mcpLauncher}/bin/hermes-mcp-supergateway";
        User = mcpUser;
        Group = mcpGroup;
        # Defense in depth: never let a user-namespace remap turn the
        # gateway group into nobody (see mcpUser above). Explicit false
        # keeps the nominal group mapping even if a future hardening
        # default flips PrivateUsers on for this unit.
        PrivateUsers = false;
        # Match the gateway's UMask so files mcp-serve writes stay
        # group-readable/writable for the gateway user.
        UMask = "0007";
        Restart = "on-failure";
        RestartSec = 5;
        # mcp-serve spawns hermes as a child; supergateway must take it down with the service.
        KillMode = "control-group";
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        # ProtectSystem=strict makes everything read-only except
        # ReadWritePaths; stateDir must exist or the namespace setup
        # fails with 226/NAMESPACE. tmpfiles (below) creates it.
        ReadWritePaths = [ stateDir ];
        NoNewPrivileges = true;
      };

      environment = mcpEnv // {
        # systemd's default PATH (from the systemd module) would conflict;
        # force ours so hermes/supergateway resolve deterministically.
        PATH = lib.mkForce (lib.makeBinPath [ pkgs.bash ]);
      };
    };

    # No separate hermes-mcp user: the unit runs as the gateway user
    # (mcpUser above), which upstream creates when createUser is on.

    # ProtectSystem=strict + ReadWritePaths=[stateDir] needs the
    # directory to exist at namespace setup; create it if the
    # gateway has not (mirrors the stub and bare-metal cases).
    systemd.tmpfiles.rules = lib.mkIf mcpCfg.enable [
      "d ${stateDir} 2770 ${user} ${group} -"
    ];
  };
}
