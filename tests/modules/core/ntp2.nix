{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# core ntp module enables chrony with NTS and disables timesyncd.
# Assert the rendered service state and chrony config instead of
# a live clock sync against the public servers.
pkgs.testers.runNixOSTest {
  name = "core-ntp";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files chronyd.service | grep -q chronyd.service")
    machine.succeed("systemctl is-enabled chronyd.service | grep -q enabled")
    machine.succeed("which chronyc")
    machine.succeed("grep -q 'iburst' $(systemctl show chronyd.service -p ExecStart --value | grep -oE '/nix/store/[^ ]*-chrony\\.conf')")
    machine.succeed("grep -q 'time.cloudflare.com' $(systemctl show chronyd.service -p ExecStart --value | grep -oE '/nix/store/[^ ]*-chrony\\.conf')")
    machine.fail("systemctl is-active --quiet systemd-timesyncd.service")
  '';
}
