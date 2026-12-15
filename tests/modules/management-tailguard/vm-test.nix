{
  pkgs,
  lib,
  system,
  self,
  ...
}:

# VM test: boot a NixOS machine with TailGuard enabled on the
# manager role (same wiring as machines/home-desktop) and require
# every tailguard unit to reach active. The peer endpoint is
# unroutable, so containerboot stays up without a tailnet login;
# WG keys are valid base64 so wg-quick accepts the config.
let
  testPrivateKey = "GOjjhJ9d7uJ8IKisqzFG0Yiy48YQdAviu1Hw/xEgJN8=";
  testPeerKey = "qB0JADxfu+/s8tqcbaqIj1X8QB+HDbTOtK8QWsDqyys=";
in
pkgs.testers.runNixOSTest {
  name = "management-tailguard-vm";

  # node.pkgs shares one pkgs for the VM; apply the stub overlay here
  # because node modules cannot set nixpkgs.overlays when it is set.
  node.pkgs = lib.mkForce (pkgs.extend (
    final: prev: {
      my = (prev.my or { }) // {
        # writeShellScriptBin puts a single binary named "tailguard"
        # in bin/, but the module references bin/containerboot,
        # bin/tailscale, bin/tailscaled and bin/tgdaemon-webui.
        # runCommand lets the stub provide all four names.
        tailguard = final.runCommand "tailguard" { } ''
          mkdir -p $out/bin
          for name in containerboot tgdaemon-webui tailscaled; do
            cat > $out/bin/$name <<'EOS'
          #!/bin/sh
          exec sleep infinity
          EOS
          done
          cat > $out/bin/tailscale <<'EOS'
          #!/bin/sh
          case "$*" in
            *"ip -4"*) echo 100.99.0.2 ;;
            *"ip -6"*) echo fd99::2 ;;
          esac
          EOS
          chmod +x $out/bin/containerboot $out/bin/tgdaemon-webui $out/bin/tailscaled $out/bin/tailscale
        '';
      };
    }
  ));
  node.specialArgs = { inherit lib; };

  nodes.machine = { config, lib, pkgs, ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable; core sets system.activatable from it.
    my.system.core.mutableSystem = true;
    my.system.management.manager = {
      enable = true;
      vpn = {
        enable = true;
        address = "10.99.0.2/32";
        port = 51820;
        mtu = 1312;
        dnsServers = [ ];
        peers = [
          {
            publicKey = testPeerKey;
            allowedIPs = [ "10.99.0.3/32" ];
          }
        ];
        tailguard = {
          enable = true;
          webuiPort = 18080;
        };
      };
    };
    # Real private key for wg-quick; the module renders
    # PrivateKeyFile from the sops path, which does not exist here.
    environment.etc."tailguard-test/wg0.key" = {
      mode = "0600";
      text = testPrivateKey + "\n";
    };
    # Override the module's rendered privateKeyFile path.
    my.system.management.manager.vpn.privateKeyFile = lib.mkForce "/etc/tailguard-test/wg0.key";
    # VM has no route to 192.0.2.1; wg-quick must not wait on DNS.
    networking.useDHCP = false;
    services.resolved.enable = lib.mkForce false;
  };

  testScript = ''
    machine.start()

    # All tailguard units active: main daemon, the two oneshot
    # helpers (remain active after exit) and the reresolve timer.
    # The reresolve service itself is oneshot without
    # RemainAfterExit, so it is started explicitly and must exit 0.
    machine.wait_for_unit("tailguard.service")
    machine.succeed("systemctl is-active --quiet tailguard.service")
    machine.wait_for_unit("tailguard-network.service")
    machine.succeed("systemctl is-active --quiet tailguard-network.service")
    machine.wait_for_unit("tailguard-destip.service")
    machine.succeed("systemctl is-active --quiet tailguard-destip.service")
    machine.wait_for_unit("tailguard-reresolve.timer")
    machine.succeed("systemctl is-active --quiet tailguard-reresolve.timer")

    machine.succeed("wg show wg0 listen-port")
    machine.succeed("systemctl start tailguard-reresolve.service")
    # Oneshot without RemainAfterExit is inactive again right after
    # exiting 0, so wait_for_unit would fail; check is-failed instead.
    machine.fail("systemctl is-failed --quiet tailguard-reresolve.service")
    machine.succeed("systemctl is-active --quiet tailguard.service")
    machine.fail("systemctl is-active --quiet wg-quick-wg0.service")
  '';
}
