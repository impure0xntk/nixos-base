{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# mcp hub module runs mcpjungle as a systemd service with the
# configured port, installs the wrapper binary on PATH and creates
# the mcpjungle system user. Assert the rendered unit, its ExecStart
# port and the binary instead of registering a live MCP server. The
# second node proves the unit and binary stay absent while the hub
# is off.
pkgs.testers.runNixOSTest {
  name = "mcp-hub";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.mcp = {
      enable = true;
      hub = {
        enable = true;
        port = 15101;
      };
    };
  };

  nodes.hubOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files mcpjungle.service | grep -q mcpjungle.service")
    machine.succeed("systemctl is-enabled mcpjungle.service | grep -q enabled")
    machine.succeed("systemctl show mcpjungle -p ExecStart | grep -q -- '--port 15101'")
    machine.succeed("which mcpjungle")
    machine.succeed("id mcpjungle")

    hubOff.start()
    hubOff.fail("systemctl is-active --quiet mcpjungle.service")
    hubOff.succeed("! systemctl list-unit-files mcpjungle.service | grep -q mcpjungle.service")
    hubOff.fail("which mcpjungle")
  '';
}
