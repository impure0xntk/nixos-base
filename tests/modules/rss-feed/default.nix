{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# rss-feed module wraps services.miniflux. The module sets
# CREATE_ADMIN=false and LISTEN_ADDR from host/port. miniflux needs
# PostgreSQL to serve, so assert the rendered unit environment and
# enablement instead of a live feed fetch. The second node proves
# the module stays inert while disabled.
pkgs.testers.runNixOSTest {
  name = "rss-feed-miniflux";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.rss-feed = {
      enable = true;
      host = "[IP_ADDRESS]";
      port = 16063;
    };
  };

  nodes.rssFeedOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files miniflux.service | grep -q miniflux.service")
    machine.succeed("systemctl is-enabled miniflux.service | grep -q enabled")
    machine.succeed("systemctl cat miniflux.service | grep -qF 'LISTEN_ADDR=[IP_ADDRESS]:16063'")
    machine.succeed("systemctl cat miniflux.service | grep -q 'CREATE_ADMIN=0'")

    rssFeedOff.start()
    rssFeedOff.fail("systemctl is-active --quiet miniflux.service")
    rssFeedOff.succeed("! systemctl list-unit-files miniflux.service | grep -q miniflux.service")
  '';
}
