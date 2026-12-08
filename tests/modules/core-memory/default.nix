{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# core memory-management enables earlyoom in place of systemd-oomd
# and drops swap. Assert the rendered service state and unit
# arguments instead of provoking a live out-of-memory kill.
pkgs.testers.runNixOSTest {
  name = "core-memory-management2";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files earlyoom.service | grep -q earlyoom.service")
    machine.succeed("systemctl is-enabled earlyoom.service | grep -q enabled")
    machine.succeed("systemctl is-active --quiet earlyoom.service")
    machine.succeed("systemctl show earlyoom.service | grep -q earlyoom")
    machine.succeed("grep -r -q -- '--avoid' /nix/store/*-earlyoom*/etc/default/earlyoom")
    machine.succeed("systemctl is-active systemd-oomd.service && exit 1 || exit 0")
    machine.succeed("swapon --show | wc -l | grep -q '^0$'")
  '';
}
