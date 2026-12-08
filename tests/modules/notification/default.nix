{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# notification module wraps services.gotify. Assert unit state,
# custom host/port propagation into rendered environment, non-default
# extraEnvironment, and the negative case on a second node where the
# module is never enabled.
pkgs.testers.runNixOSTest {
  name = "notification-gotify";
  node.specialArgs = { inherit lib; };
  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.notification = {
      enable = true;
      host = "127.0.0.1";
      port = 16061;
      extraEnvironment.GOTIFY_SERVER_STREAM_MAXCLIENT = "7";
    };
  };
  nodes.notificationOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };
  testScript = ''
    machine.start()
    # Poll until the unit is active. wait_for_unit fails fast once boot
    # reaches multi-user.target but before this unit's job is enqueued,
    # and the VM keeps booting past that point.
    try:
        machine.wait_until_succeeds("systemctl is-active --quiet gotify-server.service")
    except Exception:
        machine.succeed("journalctl -u gotify-server.service --no-pager -n 50")
        raise
    machine.succeed("systemctl is-active --quiet gotify-server.service")
    machine.succeed("systemctl is-enabled gotify-server.service | grep -q enabled")
    # Custom host/port reach the rendered environment, not the defaults.
    machine.succeed("systemctl cat gotify-server.service | grep -qF 'GOTIFY_SERVER_LISTENADDR=127.0.0.1'")
    machine.succeed("systemctl cat gotify-server.service | grep -q GOTIFY_SERVER_PORT=16061")
    machine.succeed("systemctl cat gotify-server.service | grep -q GOTIFY_SERVER_STREAM_MAXCLIENT=7")
    machine.wait_until_succeeds("curl -sf http://127.0.0.1:16061/ | grep -qi gotify")

    notificationOff.start()
    notificationOff.fail("systemctl is-active --quiet gotify-server.service")
    notificationOff.succeed("! systemctl list-unit-files gotify-server.service | grep -q gotify-server.service")
  '';
}
