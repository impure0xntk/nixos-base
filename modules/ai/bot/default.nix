{ config, lib, pkgs, inputs, hermesLockFile ? null, ... }:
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
  hermesVersionMatch = if hermesRef == null then null else builtins.match "v([0-9]+\\.[0-9]+\\.[0-9]+)" hermesRef;
  # Lazy fn: only fires when cfg.enable, so disabled evaluators keep working
  # (note `callPackage`'s `packages` are also lazy).
  mkHermesPackage = _:
    if hermesVersionMatch == null then
      throw "my.system.ai.bot requires inputs.hermes-agent pinned to a vX.Y.Z release tag (e.g. github:NousResearch/hermes-agent/v1.0.2), got ref=${toString hermesRef}; a tagless pin would stamp baseVersion 0.0.0 and block requires_hermes plugins"
    else
      inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default.override {
        version = builtins.head hermesVersionMatch;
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
    HOME = stateDir;
  };

  # Streamable HTTP only, on /mcp. No auth key: the closed-network reverse
  # proxy is the gate, so supergateway is started without --apiKeyFile.
  # The service user differs from the gateway user; the unit's
  # SupplementaryGroups adds the gateway group, because HERMES_HOME is
  # group-writable (2770) and resolves membership only for the process,
  # unlike the user's extraGroups which systemd ignores for User= services.
  mcpUser = "hermes-mcp";
  mcpGroup = "hermes";

  supergatewayArgs = [
    "--stdio"
    "${hermesExe} mcp-serve"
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
in {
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
    } // cfg.settings;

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
        # extraGroups on the user def does not apply to a User= service:
        # systemd sets groups from Group=/SupplementaryGroups= only, so
        # without this the child hermes gets EACCES on the 2770 HERMES_HOME.
        SupplementaryGroups = [ group ];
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

    users.users.${mcpUser} = lib.mkIf mcpCfg.enable {
      isSystemUser = true;
      group = mcpGroup;
      home = stateDir;
      shell = pkgs.bashInteractive;
    };

    users.groups.${mcpGroup} = lib.mkIf mcpCfg.enable { };

    # ProtectSystem=strict + ReadWritePaths=[stateDir] needs the
    # directory to exist at namespace setup; create it if the
    # gateway has not (mirrors the stub and bare-metal cases).
    systemd.tmpfiles.rules = lib.mkIf mcpCfg.enable [
      "d ${stateDir} 2770 ${user} ${group} -"
    ];
  };
}
