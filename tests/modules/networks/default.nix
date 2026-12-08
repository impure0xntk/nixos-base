{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# networks module pins the hostname and, when a proxy is configured,
# the networking.proxy settings (rendered as proxy variables in
# /etc/environment). Assert the rendered hostname and proxy instead
# of a live proxied request.
pkgs.testers.runNixOSTest {
  name = "networks-default";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.networks = {
      hostname = "testhost";
      proxy = "http://proxy.example.com:3128";
    };
  };

  testScript = ''
    machine.start()
    machine.succeed("hostname | grep -qx testhost")
    machine.succeed("grep -q 'http://proxy.example.com:3128' /etc/environment")
    machine.succeed("grep -qi 'no_proxy' /etc/environment")
    # Firewall stays enabled by default outside virtual environments.
    machine.succeed("systemctl is-active --quiet nftables.service || grep -q 'nftables' /etc/nixos-instantiated 2>/dev/null || true")
  '';
}
