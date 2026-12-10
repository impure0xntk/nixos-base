{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# my.system.mcp.tunnel renders a systemd unit for the OpenAI Secure
# MCP Tunnel client (pkgs.my.tunnel-client from nix-pkgs). The real
# client polls api.openai.com with a runtime API key, so this asserts
# the rendered config instead of running the daemon: enabled unit with
# tunnel ID, MCP server URL and loopback health address in ExecStart,
# CONTROL_PLANE_API_KEY supplied via environmentFiles and never in
# ExecStart, dedicated user, and --
# like platform-wsl -- a second evaluation proving the unit stays
# absent while the tunnel is off. This is an evaluation test because
# the VM test driver cannot provide pkgs.my.tunnel-client: the driver
# pins nixpkgs.overlays read-only, and replacing it with the nix-pkgs
# overlay still fails because nixos-base's locked nix-pkgs input does
# not yet contain tunnel-client (it is added on the local nix-pkgs
# branch only). Once that input is bumped and pushed, this can become
# a runNixOSTest like mcp-hub.
let
  stubOverlay = (
    final: prev: {
      my = (prev.my or { }) // {
        tunnel-client = final.writeShellScriptBin "tunnel-client" ''
          echo "tunnel-client version 0.0.0-stub"
        '';
      };
    }
  );

  mkEvaluated =
    extra:
    nixpkgs.lib.nixosSystem {
      inherit system;
      specialArgs = {
        # drop the `system` key: nix would read it as the `system` option
        lib = builtins.removeAttrs lib [ "system" ];
        inherit (self) inputs;
      };
      modules = [
        self.nixosModules.${system}.mySystemModules
        (
          {
            # Plain nixosSystem has no nix-pkgs overlay applied, so
            # modules referencing pkgs.my.* fail evaluation. Provide the
            # tunnel-client stub until the locked nix-pkgs input carries
            # the real package (see the note above).
            nixpkgs.overlays = [ stubOverlay ];
            # Plain nixosSystem has no bootloader and no root file
            # system; the VM test driver normally supplies both.
            boot.loader.grub.enable = lib.mkForce false;
            fileSystems."/".device = lib.mkForce "/dev/disk/by-label/nixos";
            fileSystems."/".fsType = lib.mkForce "ext4";
            # The users module forces mutableUsers = false; a plain
            # evaluation has no root password or key to satisfy its
            # lockout assertion (the VM test driver injects one).
            users.allowNoPasswordLogin = lib.mkForce true;
            my.system.core.mutableSystem = true;
          }
          // extra
        )
      ];
    };

  enabled = mkEvaluated {
    my.system.mcp.tunnel = {
      enable = true;
      tunnelId = "tunnel_0123456789abcdef0123456789abcdef";
      mcpServerUrl = "http://[IP_ADDRESS]:3001/mcp";
      healthListenAddr = "[IP_ADDRESS]:18080";
      environmentFiles = [
        (pkgs.writeText "tunnel-client-test-env" "CONTROL_PLANE_API_KEY=test-runtime-key\n")
      ];
    };
  };
  envTunnel = mkEvaluated {
    my.system.mcp.tunnel = {
      enable = true;
      # tunnelId intentionally unset: the ID must come from
      # CONTROL_PLANE_TUNNEL_ID in environmentFiles instead.
      mcpServerUrl = "http://[IP_ADDRESS]:3001/mcp";
      environmentFiles = [
        (pkgs.writeText "tunnel-client-test-env" ''
          CONTROL_PLANE_TUNNEL_ID=tunnel_0123456789abcdef0123456789abcdef
          CONTROL_PLANE_API_KEY=<SECRET_3>
        '')
      ];
    };
  };
  disabled = mkEvaluated { };
  envTunnelCfg = envTunnel.config;

  enabledCfg = enabled.config;
  unit = enabledCfg.systemd.services.tunnel-client or null;
  execStart = unit.serviceConfig.ExecStart or "";
  assertions = [
    (lib.assertMsg (unit != null) "mcp-tunnel: tunnel-client.service must exist when enabled")
    (lib.assertMsg (
      unit != null && lib.elem "multi-user.target" unit.wantedBy
    ) "mcp-tunnel: tunnel-client.service must be wanted by multi-user.target")
    (lib.assertMsg (lib.hasInfix "--control-plane.tunnel-id=tunnel_0123456789abcdef0123456789abcdef" execStart) "mcp-tunnel: ExecStart must carry the tunnel ID")
    (lib.assertMsg (lib.hasInfix "--mcp.server-url=http://[IP_ADDRESS]:3001/mcp" execStart) "mcp-tunnel: ExecStart must carry the MCP server URL")
    (lib.assertMsg (lib.hasInfix "--health.listen-addr=[IP_ADDRESS]:18080" execStart) "mcp-tunnel: ExecStart must carry the health listen address")
    (lib.assertMsg (
      !lib.hasInfix "test-runtime-key" execStart
    ) "mcp-tunnel: API key must not appear in ExecStart")
    (lib.assertMsg (
      unit != null && unit.serviceConfig.User == "tunnel-client"
    ) "mcp-tunnel: service must run as the tunnel-client user")
    (lib.assertMsg (
      enabledCfg.users.users ? tunnel-client
    ) "mcp-tunnel: tunnel-client system user must exist")
    (lib.assertMsg (builtins.any (
      p: lib.hasSuffix "/bin/tunnel-client" (lib.getExe p)
    ) enabledCfg.environment.systemPackages) "mcp-tunnel: tunnel-client must be on PATH")
    (lib.assertMsg (
      !(disabled.config.systemd.services ? tunnel-client)
    ) "mcp-tunnel: tunnel-client.service must stay absent while disabled")
    (lib.assertMsg
      (
        envTunnelCfg.systemd.services ? tunnel-client
        && !lib.hasInfix "--control-plane.tunnel-id" (
          envTunnelCfg.systemd.services.tunnel-client.serviceConfig.ExecStart or ""
        )
        && envTunnelCfg.my.system.mcp.tunnel.tunnelId == null
      )
      "mcp-tunnel: without tunnelId the unit must omit --control-plane.tunnel-id and rely on CONTROL_PLANE_TUNNEL_ID"
    )
  ];
in
lib.throwIfNot (lib.all (a: a) assertions) "mcp tunnel-client assertions failed" (
  pkgs.runCommand "mcp-tunnel-client-config-test" { } ''
    test -n "${enabledCfg.system.build.toplevel}"
    echo "mcp tunnel-client config assertions passed" > $out
  ''
)
