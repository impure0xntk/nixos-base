{ nixpkgs, pkgs, lib, system, self, ... }:

# Asserts the post-quantum hybrid key exchange is pinned and that no classical
# algorithm leaks into the kex list while requirePostQuantum is on.
pkgs.testers.runNixOSTest {
  name = "security-crypto";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];

    my.system.core.mutableSystem = true;
    my.system.security.crypto.enable = true;

    # The crypto module pins the algorithms through services.openssh.settings,
    # which sshd only reads when the daemon is enabled.
    services.openssh.enable = true;
  };

  testScript = ''
    machine.start()

    # sshd is not started (no host keys in the test node), so assert on the
    # generated config, which is the exact file sshd would read.
    machine.succeed(
        "grep -q '^KexAlgorithms mlkem768x25519-sha256,' /etc/ssh/sshd_config"
    )
    machine.succeed(
        "grep -q '^Ciphers chacha20-poly1305@openssh.com,' /etc/ssh/sshd_config"
    )
    machine.succeed(
        "grep -q '^Macs hmac-sha2-512-etm@openssh.com,' /etc/ssh/sshd_config"
    )

    # No classical key exchange survives while requirePostQuantum is on.
    machine.fail("grep -q 'curve25519-sha256' /etc/ssh/sshd_config")
  '';
}
