{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# desktop rdp module enables services.xrdp on the configured port
# and wires the sesman config into /etc. Assert the rendered unit
# and config instead of a live RDP session. The second node proves
# xrdp stays absent while rdp is off.
pkgs.testers.runNixOSTest {
  name = "desktop-rdp";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core = {
      mutableSystem = true;
      headless = false;
    };
    # The test driver pins nixpkgs.overlays read-only and rejects the
    # overlay desktop/common adds for fcitx5. Force an empty list so
    # evaluation keeps the tester-provided package set.
    nixpkgs.overlays = lib.mkForce [ ];
    my.system.desktop.rdp = {
      enable = true;
      port = 13389;
    };
  };

  nodes.rdpOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core = {
      mutableSystem = true;
      headless = false;
    };
    nixpkgs.overlays = lib.mkForce [ ];
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files xrdp.service | grep -q xrdp.service")
    machine.succeed("systemctl is-enabled xrdp.service | grep -q enabled")
    machine.succeed("systemctl cat xrdp.service | grep -q '13389'")
    machine.succeed("test -f /etc/xrdp/sesman.ini")

    rdpOff.start()
    rdpOff.fail("systemctl is-active --quiet xrdp.service")
    rdpOff.succeed("! systemctl list-unit-files xrdp.service | grep -q xrdp.service")
  '';
}
