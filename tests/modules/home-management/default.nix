{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# home-management module wraps services.homebox. The wrapped
# module renders the assets host, port and storage settings into
# the unit environment, so assert the unit enablement and those
# variables instead of a live asset round-trip. The second node
# proves the module stays inert while disabled.
pkgs.testers.runNixOSTest {
  name = "home-management-homebox";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.home-management.assets = {
      enable = true;
      host = "192.168.1.10";
      port = 15080;
      oidc.provider = {
        issuerUrl = "https://auth.example.com";
        clientId = "unused";
      };
    };
  };

  nodes.homeboxOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files homebox.service | grep -q homebox.service")
    machine.succeed("systemctl is-enabled homebox.service | grep -q enabled")
    machine.succeed("systemctl show homebox.service -p Environment | grep -q 'HBOX_WEB_PORT=15080'")
    machine.succeed("systemctl show homebox.service -p Environment | grep -q 'HBOX_WEB_HOST=192.168.1.10'")
    machine.succeed("systemctl show homebox.service -p Environment | grep -q 'HBOX_STORAGE_CONN_STRING=file:///var/lib/homebox'")

    homeboxOff.start()
    homeboxOff.fail("systemctl is-active --quiet homebox.service")
    homeboxOff.succeed("! systemctl list-unit-files homebox.service | grep -q homebox.service || ! systemctl is-enabled homebox.service | grep -q enabled")
  '';
}
