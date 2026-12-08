{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# core minimal profile drops printing, speech and nano. Assert
# the rendered absence of those services and tools instead of a
# full profile comparison.
pkgs.testers.runNixOSTest {
  name = "core-minimal2";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.fail("systemctl is-active --quiet cups.service")
    machine.fail("systemctl is-active --quiet speech-dispatcher.service")
    machine.fail("which nano")
    machine.fail("which nixos-generate-config")
  '';
}
