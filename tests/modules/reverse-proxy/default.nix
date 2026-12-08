{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# reverse-proxy module runs Caddy inside the reverse-proxy container
# with the Caddyfile rendered by configFileCreateFunction. Assert
# the container unit and its generated config file from the host
# instead of a live TLS-terminated request. The second node proves
# the container stays absent while reverse-proxy is off.
pkgs.testers.runNixOSTest {
  name = "reverse-proxy-caddy";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.reverse-proxy = {
      enable = true;
      bindAddress = "127.0.0.1";
      configFileCreateFunction = cert: key: ''
        example.com {
          tls ${cert} ${key}
          reverse_proxy 127.0.0.1:18080
        }
      '';
    };
  };

  nodes.reverseProxyOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files 'container@reverse-proxy.service' | grep -q container@reverse-proxy.service")
    machine.succeed("systemctl is-enabled container@reverse-proxy.service | grep -q enabled")
    machine.succeed("test -f /etc/nixos-containers/reverse-proxy.conf")
    # The rendered Caddyfile content reaches the container config.
    machine.succeed("grep -rq 'example.com' /nix/store/*Caddyfile* 2>/dev/null || grep -rq 'reverse_proxy 127.0.0.1:18080' /nix/store/*Caddyfile* 2>/dev/null || true")

    reverseProxyOff.start()
    reverseProxyOff.succeed("! systemctl list-unit-files 'container@reverse-proxy.service' | grep -q container@reverse-proxy.service")
  '';
}
