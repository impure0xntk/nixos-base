{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# desktop common enables the X server, greetd and PipeWire when the
# system is not headless. Assert the rendered unit enablement and
# display manager config instead of a live graphical session. The
# second node keeps headless enabled, which leaves the desktop off.
pkgs.testers.runNixOSTest {
  name = "desktop-common";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core = {
      mutableSystem = true;
      headless = false;
    };
    # The test driver pins nixpkgs.overlays read-only, which rejects
    # the overlay this module adds for fcitx5. Force the empty list
    # so evaluation keeps the tester-provided package set.
    nixpkgs.overlays = lib.mkForce [ ];
  };

  nodes.desktopOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files greetd.service | grep -q greetd.service")
    machine.succeed("systemctl is-enabled greetd.service | grep -q enabled")
    machine.succeed("systemctl list-unit-files pipewire.service | grep -q pipewire.service")
    machine.succeed("grep -q 'tuigreet' $(systemctl show greetd.service -p ExecStart --value | grep -oE '/nix/store/[^ ]*-greetd\\.toml')")

    desktopOff.start()
    desktopOff.succeed("! systemctl list-unit-files greetd.service | grep -q greetd.service")
  '';
}
