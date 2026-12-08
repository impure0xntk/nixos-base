{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# secrets-store module enables sops-nix age key generation at the
# fixed key file. Assert the generated age key exists after boot
# instead of decrypting a live secret. The second node imports no
# mySystemModules and proves the key file stays absent without the
# module.
pkgs.testers.runNixOSTest {
  name = "secrets-store-sops";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
  };

  nodes.noSecretsStore = { ... }: {
    system.stateVersion = "24.11";
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("test -f /var/lib/sops-nix/key.txt")
    machine.succeed("grep -q 'AGE-SECRET-KEY' /var/lib/sops-nix/key.txt")

    noSecretsStore.start()
    noSecretsStore.fail("test -e /var/lib/sops-nix/key.txt")
  '';
}
