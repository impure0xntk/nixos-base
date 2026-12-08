{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# clamav module wraps services.clamav with a local daemon,
# and its excludes/vscode.nix paths land in the daemon ExcludePath.
# updater and periodic scanner. Assert the rendered unit
# enablement and daemon config instead of a live virus-database
# download. The second node proves the module stays inert while
# disabled.
pkgs.testers.runNixOSTest {
  name = "security-clamav";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.security.clamav.enable = true;
  };

  nodes.clamavOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files clamav-daemon.service | grep -q clamav-daemon.service")
    machine.succeed("systemctl is-enabled clamav-daemon.service | grep -q enabled")
    machine.succeed("grep -q 'OnAccessExtraScanning' /etc/clamav/clamd.conf")
    machine.succeed("test -f /etc/clamav/clamd.conf")
    # excludes/vscode.nix paths reach the daemon exclude list.
    machine.succeed("grep -q 'ExcludePath' /etc/clamav/clamd.conf")
    machine.succeed("grep -q 'vscode/extensions' /etc/clamav/clamd.conf")
    machine.succeed("grep -q 'github.copilot' /etc/clamav/clamd.conf")

    clamavOff.start()
    clamavOff.fail("systemctl is-active --quiet clamav-daemon.service")
    clamavOff.succeed("! systemctl is-enabled clamav-daemon.service | grep -q enabled")
  '';
}
