{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# auth module passes cfg.settings straight into services.authelia.
# Authelia needs its own secrets and storage wiring to serve, so
# assert the unit exists and the rendered settings file carries the
# server address and port instead of a live login. The second node
# proves the module stays inert while disabled.
pkgs.testers.runNixOSTest {
  name = "auth-authelia";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.auth = {
      enable = true;
      settings = {
        instances.main = {
          enable = true;
          # Authelia rejects secret files inside the Nix store, so
          # the test creates them under /run at boot instead.
          secrets.manual = true;
          settings = {
            server.address = "tcp://[IP_ADDRESS]:19000";
            authentication_backend.file.path = "/var/lib/authelia/users.yml";
            storage.local.path = "/var/lib/authelia/db.sqlite3";
          };
        };
      };
    };
  };

  nodes.authOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files authelia-main.service | grep -q authelia-main.service")
    machine.succeed("systemctl is-enabled authelia-main.service | grep -q enabled")
    machine.succeed("cfg=$(systemctl cat authelia-main.service | grep -o '/nix/store/[^ ]*config.yml' | head -1); test -n \"$cfg\" && grep -qF '[IP_ADDRESS]:19000' \"$cfg\"")
    machine.succeed("cfg=$(systemctl cat authelia-main.service | grep -o '/nix/store/[^ ]*config.yml' | head -1); grep -qF 'users.yml' \"$cfg\"")

    authOff.start()
    authOff.fail("systemctl is-active --quiet authelia-main.service")
    authOff.succeed("! systemctl list-unit-files authelia-main.service | grep -q authelia-main.service")
  '';
}
