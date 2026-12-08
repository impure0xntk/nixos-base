{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# native-linux platform selects the zen kernel packages. Assert the
# running kernel is the zen flavour instead of comparing the full
# kernel config.
pkgs.testers.runNixOSTest {
  name = "platform-native-linux";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [
      self.nixosModules.${system}.mySystemModules
      self.nixosModules.${system}.mySystemPlatform.native-linux
    ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.succeed("uname -r | grep -qi zen")
    machine.succeed("grep -q zen /proc/version")
  '';
}
