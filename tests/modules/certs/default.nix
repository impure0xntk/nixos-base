{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# certs module wraps security.acme defaults. Declare one cert with a
# webhook so no real issuance is attempted offline; assert the per-cert
# unit exists and the default email reaches the order script. The
# second node proves the module stays inert while disabled.
pkgs.testers.runNixOSTest {
  name = "certs-default";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.certs = {
      enable = true;
      defaultEmail = "admin@example.com";
      certs.example = {
        domain = "example.com";
        inheritDefaults = false;
        webroot = "/var/lib/acme/acme-challenge";
        email = "admin@example.com";
      };
    };
  };

  nodes.certsOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files acme-example.service | grep -q acme-example.service")
    machine.succeed("systemctl list-unit-files acme-order-renew-example.service | grep -q acme-order-renew-example.service")
    machine.succeed("s=$(systemctl show acme-order-renew-example -p ExecStart | grep -o '/nix/store/[^ ]*unit-script-acme-order-renew-example[^ ]*' | head -1) && test -n \"$s\" && grep -qF 'admin@example.com' \"$s\"")

    certsOff.start()
    certsOff.succeed("! systemctl list-unit-files acme-example.service | grep -q acme-example.service")
  '';
}
