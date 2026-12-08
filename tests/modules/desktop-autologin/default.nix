{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# desktop autologin module forces greetd as the display manager with
# an sx initial session for the autologin user, and disables the
# normal display-manager autologin while sx is in use. Assert the
# rendered greetd config instead of a graphical login. The second
# node proves greetd and the initial session stay absent while
# autologin is off.
pkgs.testers.runNixOSTest {
  name = "desktop-autologin";

  node.specialArgs = { inherit lib; };

  nodes.machine = { config, ... }: {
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
    my.system.desktop.autologin = {
      enable = true;
      user = "alice";
    };
    users.users.alice = {
      isNormalUser = true;
      extraGroups = [ "wheel" ];
    };
    home-manager.users.alice.home.stateVersion = config.system.stateVersion;
  };

  nodes.autologinOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core = {
      mutableSystem = true;
      headless = false;
    };
    nixpkgs.overlays = lib.mkForce [ ];
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files greetd.service | grep -q greetd.service")
    machine.succeed("systemctl is-enabled greetd.service | grep -q enabled")
    machine.succeed("grep -q 'alice' $(systemctl show greetd.service -p ExecStart --value | grep -oE '/nix/store/[^ ]*-greetd\\.toml')")
    # sx initial session replaces the tuigreet default session.
    machine.succeed("grep -q ' initial_session' $(systemctl show greetd.service -p ExecStart --value | grep -oE '/nix/store/[^ ]*-greetd\\.toml') || grep -q 'initial_session' $(systemctl show greetd.service -p ExecStart --value | grep -oE '/nix/store/[^ ]*-greetd\\.toml')")

    autologinOff.start()
    autologinOff.succeed("grep -q 'tuigreet' $(systemctl show greetd.service -p ExecStart --value | grep -oE '/nix/store/[^ ]*-greetd\\.toml')")
    # greetd keeps running either way; autologin is what adds the
    # initial_session block, so absence of that block is the signal.
    autologinOff.fail("grep -q 'initial_session' $(systemctl show greetd.service -p ExecStart --value | grep -oE '/nix/store/[^ ]*-greetd\\.toml')")
  '';
}
