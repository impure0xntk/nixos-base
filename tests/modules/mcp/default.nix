{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# mcp module renders each enabled preset server (and custom server)
# into a JSON config file under serverGroupFiles. The generated files
# are store paths in the node config, so the test consumes them
# through /etc symlinks and asserts the merged preset command and the
# custom-server passthrough. The second node proves no files are
# generated while mcp is off.
pkgs.testers.runNixOSTest {
  name = "mcp-preset-servers";

  node.specialArgs = { inherit lib; };

  nodes.machine = { config, pkgs, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.mcp = {
      enable = true;
      servers.global = {
        presetServers = {
          git.enable = true;
          nixos = {
            enable = true;
            args = [ "--verbose" ];
          };
        };
        customServers.myserver.configFile = pkgs.writeText "myserver-custom.json" ''
          {"command":"/bin/true","args":[]}
        '';
      };
    };
    # Consume the generated config files so they land in the VM.
    environment.etc."mcp-test/git.json".source =
      config.my.system.mcp.serverGroupFiles.global.configFiles.git.configFile;
    environment.etc."mcp-test/nixos.json".source =
      config.my.system.mcp.serverGroupFiles.global.configFiles.nixos.configFile;
    environment.etc."mcp-test/myserver.json".source =
      config.my.system.mcp.serverGroupFiles.global.configFiles.myserver.configFile;
  };

  nodes.mcpOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    # Preset git server merges to its preset command.
    machine.succeed("grep -q 'command' /etc/mcp-test/git.json")
    machine.succeed("grep -q 'mcp-server-git' /etc/mcp-test/git.json")
    # Preset nixos server carries the args override.
    machine.succeed("grep -q 'mcp-nixos' /etc/mcp-test/nixos.json")
    machine.succeed("grep -q -- '--verbose' /etc/mcp-test/nixos.json")
    # Custom server file passes through unchanged.
    machine.succeed("grep -q '/bin/true' /etc/mcp-test/myserver.json")
    # No playwright preset, so the chromium sduid sandbox stays off.
    machine.fail("grep -q 'playwright' /etc/mcp-test/git.json")

    mcpOff.start()
    mcpOff.fail("test -e /etc/mcp-test/git.json")
  '';
}
