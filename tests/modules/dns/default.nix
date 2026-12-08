{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# dns module wraps services.blocky. It maps customDomains into the
# generated blocky settings and forces the Quad9 upstream. Assert
# the rendered settings file and unit enablement instead of a live
# DNS query, since blocky fetches denylists over the network on
# startup. The second node proves the module stays inert while
# disabled.
pkgs.testers.runNixOSTest {
  name = "dns-blocky";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.dns = {
      enable = true;
      customDomains = {
        "mycustomdomain.local" = "192.0.2.10";
      };
    };
  };

  nodes.dnsOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files blocky.service | grep -q blocky.service")
    machine.succeed("systemctl is-enabled blocky.service | grep -q enabled")
    machine.succeed("cfg=$(systemctl cat blocky.service | grep -o '/nix/store/[^ ]*config.yaml' | head -1); test -n \"$cfg\" && grep -qF 'mycustomdomain.local' \"$cfg\" && grep -qF '192.0.2.10' \"$cfg\"")
    machine.succeed("cfg=$(systemctl cat blocky.service | grep -o '/nix/store/[^ ]*config.yaml' | head -1); grep -qF 'dns11.quad9.net' \"$cfg\"")
    machine.succeed("cfg=$(systemctl cat blocky.service | grep -o '/nix/store/[^ ]*config.yaml' | head -1); grep -qE '^\\s*dns: 53' \"$cfg\"")

    dnsOff.start()
    dnsOff.fail("systemctl is-active --quiet blocky.service")
    dnsOff.succeed("! systemctl list-unit-files blocky.service | grep -q blocky.service")
  '';
}
