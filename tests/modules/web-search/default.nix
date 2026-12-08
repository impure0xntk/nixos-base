{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# web-search module wraps services.searx with pkgs.unstable.searxng.
# searxng initializes engines over the network at startup, so in the
# offline VM it never leaves activating and no port ever opens; assert
# the rendered settings and unit enablement instead of a live query.
# The second node proves the module stays inert while disabled.
pkgs.testers.runNixOSTest {
  name = "web-search-searxng";
  node.specialArgs = { inherit lib; };
  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.web-search = {
      enable = true;
      host = "[IP_ADDRESS]";
      port = 16062;
    };
  };
  nodes.webSearchOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };
  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files searx.service | grep -q searx.service")
    machine.succeed("systemctl is-enabled searx.service | grep -q enabled")
    # Custom bind/port reach the rendered settings, not the defaults.
    machine.succeed("grep -qF \"bind_address: '[IP_ADDRESS]'\" /run/searx/settings.yml")
    machine.succeed("grep -qx '  port: 16062' /run/searx/settings.yml")
    machine.succeed("grep -q 'json' /run/searx/settings.yml")
    machine.succeed("systemctl cat searx.service | grep -q searxng-run")

    webSearchOff.start()
    webSearchOff.fail("systemctl is-active --quiet searx.service")
    webSearchOff.succeed("! systemctl list-unit-files searx.service | grep -q searx.service")
  '';
}
