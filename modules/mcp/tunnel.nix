# OpenAI Secure MCP Tunnel client (https://github.com/openai/tunnel-client,
# packaged as pkgs.my.tunnel-client in nix-pkgs). it exposes a private or
# localhost MCP server to ChatGPT, Codex and the Responses API through the
# OpenAI-hosted tunnel endpoint. The client only polls api.openai.com
# outbound; no inbound port is opened. Unit shape follows the upstream
# systemd VM deployment example: docs/deployment/systemd-vm.md.

{
  config,
  pkgs,
  lib,
  ...
}:
with lib;
with lib.types;
let
  cfg = config.my.system.mcp.tunnel;
in
{
  options.my.system.mcp.tunnel = {
    enable = mkEnableOption "OpenAI Secure MCP Tunnel client (tunnel-client)";

    tunnelId = mkOption {
      type = nullOr str;
      default = null;
      description = ''
        Tunnel ID created in the OpenAI platform Tunnels settings.
        When set, passed as --control-plane.tunnel-id. When left
        null, the tunnel ID comes from the
        CONTROL_PLANE_TUNNEL_ID environment variable instead, e.g.
        from environmentFiles (a sops template with
        CONTROL_PLANE_TUNNEL_ID=... lines), so no tunnel ID needs to
        be written in Nix options.
      '';
    };

    mcpServerUrl = mkOption {
      type = nullOr str;
      default = null;
      description = ''
        URL of the private MCP server to expose over HTTP, e.g.
        http://127.0.0.1:3001/mcp. A bare URL binds the main channel; a
        channel-qualified value such as
        "channel=main,url=https://...,unix-socket=<path>" also works.
        Mutually exclusive with mcpCommand.
      '';
    };

    mcpCommand = mkOption {
      type = nullOr str;
      default = null;
      description = ''
        Stdio MCP server command for tunnel-client to supervise, e.g.
        "python -m my_mcp_server --stdio". A bare command binds the
        main channel. Only one tunnel-client instance may run per
        tunnel ID with a stdio binding. Mutually exclusive with
        mcpServerUrl.
      '';
    };

    healthListenAddr = mkOption {
      type = str;
      default = "127.0.0.1:8080";
      description = ''
        Listen address for the loopback health/admin/UI server
        (/healthz, /readyz, /metrics, /ui). Keep it on loopback unless
        an operator network must reach those endpoints.
      '';
    };

    environmentFiles = mkOption {
      type = listOf path;
      default = [ ];
      description = ''
        Environment files sourced before starting tunnel-client.
        They must hold KEY=value lines: supply
        CONTROL_PLANE_API_KEY=<runtime API key>, e.g. from a sops
        secret owned by the tunnel-client user
        (sops.secrets."tunnel-client.env".owner = "tunnel-client").
        A file containing only the bare key does not work: systemd
        ignores lines without '=', so the key never reaches the
        process. Never put the key in Nix options; it can also be
        passed with an extraArgs file: reference
        (--control-plane.api-key=file:/run/secrets/...).
      '';
    };

    extraArgs = mkOption {
      type = listOf str;
      default = [ ];
      example = [ "--control-plane.residency=eu" ];
      description = "Extra flags appended to `tunnel-client run`, e.g. residency, proxy or mTLS options.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = (cfg.mcpServerUrl == null) != (cfg.mcpCommand == null);
        message = "Exactly one of my.system.mcp.tunnel.mcpServerUrl and my.system.mcp.tunnel.mcpCommand must be set.";
      }
    ];

    # For doctor/health/runtimes subcommands.
    environment.systemPackages = [ pkgs.my.tunnel-client ];

    # Dedicated user so that an environment file (e.g. a sops secret
    # containing CONTROL_PLANE_API_KEY) can be owned by this service
    # instead of root, like the agentgateway hub user in hub.nix.
    users.users.tunnel-client = {
      group = "tunnel-client";
      isSystemUser = true;
      home = "/var/lib/tunnel-client";
      createHome = true;
    };
    users.groups.tunnel-client = { };

    systemd.services.tunnel-client = {
      description = "OpenAI Secure MCP Tunnel client";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = lib.escapeShellArgs (
          [
            (lib.getExe pkgs.my.tunnel-client)
            "run"
            "--log.level=info"
            "--log.format=json"
            "--health.listen-addr=${cfg.healthListenAddr}"
          ]
          ++ lib.optionals (cfg.tunnelId != null) [
            "--control-plane.tunnel-id=${cfg.tunnelId}"
          ]
          ++ lib.optionals (cfg.mcpServerUrl != null) [
            "--mcp.server-url=${cfg.mcpServerUrl}"
          ]
          ++ lib.optionals (cfg.mcpCommand != null) [
            "--mcp.command=${cfg.mcpCommand}"
          ]
          ++ cfg.extraArgs
        );
        # CONTROL_PLANE_API_KEY belongs in environmentFiles, not here.
        EnvironmentFile = cfg.environmentFiles;
        Environment = lib.optionals (config.my.system.networks.proxy != "") [
          "https_proxy=${config.my.system.networks.proxy}"
          "HTTPS_PROXY=${config.my.system.networks.proxy}"
        ];
        Restart = "always";
        RestartSec = 2;
        User = "tunnel-client";
        Group = "tunnel-client";
        StateDirectory = "tunnel-client";
        ProtectSystem = "strict";
        PrivateTmp = true;
        ProtectHome = true;
        NoNewPrivileges = true;
      };
    };
  };
}
