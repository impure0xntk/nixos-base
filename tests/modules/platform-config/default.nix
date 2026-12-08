{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# platform-config module holds the platform type option that each
# machine sets. The type is pure configuration with no runtime
# artifact, so the test consumes it through an /etc file and asserts
# the configured value rendered by the module.
pkgs.testers.runNixOSTest {
  name = "platform-config-default";

  node.specialArgs = { inherit lib; };

  nodes.machine = { config, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.platform.type = "vm";
    environment.etc."platform-test/type".text = config.my.system.platform.type;
  };

  testScript = ''
    machine.start()
    machine.succeed("grep -qx vm /etc/platform-test/type")
  '';
}
