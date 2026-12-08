{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# bookmark module wraps services.karakeep and maps the port into
# the web unit environment. Karakeep needs its browser and workers
# to serve, so assert the rendered unit environment and enablement
# instead of a live bookmark fetch. The second node proves the
# module stays inert while disabled.
pkgs.testers.runNixOSTest {
  name = "bookmark-karakeep";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.bookmark = {
      enable = true;
      port = 15050;
    };
  };

  nodes.bookmarkOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files karakeep** | grep -q karakeep")
    machine.succeed("systemctl is-enabled karakeep-web.service | grep -q enabled")
    machine.succeed("systemctl cat karakeep-web.service | grep -q 'PORT=15050'")
    machine.succeed("systemctl cat karakeep-web.service | grep -q 'DISABLE_NEW_RELEASE_CHECK=true'")

    bookmarkOff.start()
    bookmarkOff.fail("systemctl is-active --quiet karakeep-web.service")
    bookmarkOff.succeed("! systemctl list-unit-files karakeep-web.service | grep -q karakeep-web.service")
  '';
}
