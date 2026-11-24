{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# The knowledgebase module resolves NoteDiscovery through `pkgs.my.notediscovery`.
# nixos-base does not apply the nix-pkgs overlay itself (the top-level flake
# injects it), so this test wraps the caller's pkgs with a stand-in package
# before handing them to the VM. `pkgs.hello` is enough: the module only ever
# calls lib.getExe on it, exactly like the real Python package.

let
  # The other tests get the overlay through the flake's pkgs; this one needs a
  # `my.notediscovery` attribute that nixos-base cannot know about, so the test
  # supplies it itself. Both pkgs bindings in scope are the same nixpkgs.
  pkgsWithNotediscovery = pkgs.extend (
    final: prev: {
      my = prev.my // {
        notediscovery = prev.hello;
      };
    }
  );
  # Exercises `configFile`: the module never renders its own config, so the
  # path just needs to reach the unit as NOTEDISCOVERY_CONFIG.
  configFile = pkgs.writeText "test-config.yaml" ''
    app:
      name: TestVault
  '';
in
pkgsWithNotediscovery.testers.runNixOSTest {
  name = "knowledgebase-notediscovery";

  # The modules call lib.my helpers, so the augmented lib from nix-lib must
  # reach the node; same pattern as the other tests in this directory.
  node.specialArgs = { inherit lib; };

  nodes.machine =
    { ... }:
    {
      imports = [ self.nixosModules.${system}.mySystemModules ];

      # Keep the node switchable. Without this core sets
      # system.activatable = false, toplevel ships no `activate`, and the VM
      # panics in initrd-switch-root before any test line runs.
      my.system.core.mutableSystem = true;

      my.system.knowledgebase = {
        enable = true;
        host = "[IP_ADDRESS]";
        port = 11000;
        # Any path works, including one outside the store; the app resolves it
        # through NOTEDISCOVERY_CONFIG instead of the packaged default.
        configFile = configFile;
        settings = {
          APP_NAME = "TestVault";
          MCP_ENABLED = "true";
          DEFAULT_THEME = "dark";
          UPLOAD_MAX_IMAGE_MB = "42";
        };
        versionControl = {
          enable = true;
          # Local-only: push needs a reachable remote, and the vault commits are
          # what this test asserts on.
          push = false;
        };
      };
    };

  testScript = ''
    machine.start()
    # The stand-in package exits immediately, so `wait_for_unit` would race the
    # restart and fail with "inactive and there are no pending jobs". Wait for the
    # unit to appear in the unit list instead; the assertions below read the
    # rendered unit, so the service does not need to stay up.
    machine.succeed("systemctl list-unit-files notediscovery.service | grep -q notediscovery.service")

    # Unit is enabled and carries the module's hardening.
    machine.succeed("systemctl is-enabled notediscovery.service | grep -q enabled")
    machine.succeed("systemctl show notediscovery -p ProtectSystem | grep -q strict")
    machine.succeed("systemctl show notediscovery -p PrivateTmp | grep -q yes")

    # The generated environment file is the last EnvironmentFile entry, so it
    # holds the module-owned defaults the assertions below read.
    machine.succeed(
        "env_file=$(systemctl show notediscovery -p EnvironmentFiles | sed -e 's/^EnvironmentFiles=//' -e 's/ .*//' | tail -1) "
        "&& grep -qF 'HOST=[IP_ADDRESS]' \"$env_file\""
    )
    machine.succeed(
        "env_file=$(systemctl show notediscovery -p EnvironmentFiles | sed -e 's/^EnvironmentFiles=//' -e 's/ .*//' | tail -1) "
        "&& grep -q '^PORT=11000$' \"$env_file\""
    )
    machine.succeed(
        "env_file=$(systemctl show notediscovery -p EnvironmentFiles | sed -e 's/^EnvironmentFiles=//' -e 's/ .*//' | tail -1) "
        "&& grep -q '^NOTES_DIR=/var/lib/notediscovery/notes$' \"$env_file\""
    )
    machine.succeed(
        "env_file=$(systemctl show notediscovery -p EnvironmentFiles | sed -e 's/^EnvironmentFiles=//' -e 's/ .*//' | tail -1) "
        "&& grep -q '^APP_NAME=TestVault$' \"$env_file\""
    )
    machine.succeed(
        "env_file=$(systemctl show notediscovery -p EnvironmentFiles | sed -e 's/^EnvironmentFiles=//' -e 's/ .*//' | tail -1) "
        "&& grep -q '^UPLOAD_MAX_IMAGE_MB=42$' \"$env_file\""
    )
    machine.succeed(
        "env_file=$(systemctl show notediscovery -p EnvironmentFiles | sed -e 's/^EnvironmentFiles=//' -e 's/ .*//' | tail -1) "
        "&& grep -q '^MCP_ENABLED=true$' \"$env_file\""
    )

    # configFile reaches the unit as NOTEDISCOVERY_CONFIG so the app resolves
    # that file instead of the one shipped in the package. Interpolated here
    # because the script has its own scope and cannot see Nix bindings.
    machine.succeed(
        "systemctl show notediscovery -p Environment "
        "| grep -qF 'NOTEDISCOVERY_CONFIG=${configFile}'"
    )
    machine.succeed("grep -q TestVault ${configFile}")

    # Version control: the timer drives the unit and nothing else, so the
    # schedule is asserted on the timer and the run is triggered by hand.
    machine.succeed("systemctl is-enabled notediscovery-vcs.timer | grep -q enabled")
    machine.succeed("systemctl show notediscovery-vcs.timer -p Unit | grep -q notediscovery-vcs.service")
    machine.succeed(
        "systemctl show notediscovery-vcs -p ProtectSystem | grep -q strict"
    )
    # The vault is the only writable path, as it is for the app itself.
    machine.succeed(
        "systemctl show notediscovery-vcs -p ReadWritePaths "
        "| grep -q '/var/lib/notediscovery/notes'"
    )

    git_bin = "${lib.getBin pkgs.git}/bin/git"
    notes_dir = "/var/lib/notediscovery/notes"

    # One manual run turns whatever is in the vault into a commit, which is the
    # behaviour the timer repeats on its calendar. Called through its store path
    # because the VM has no git on PATH of its own.
    machine.succeed(f"echo 'hello' > {notes_dir}/first.md")
    machine.succeed("systemctl start notediscovery-vcs.service")
    machine.succeed(f"{git_bin} -C {notes_dir} log -1 --pretty=%an | grep -qx NoteDiscovery")
    machine.succeed(f"[ -z \"$({git_bin} -C {notes_dir} status --porcelain)\" ]")

    # A second run with nothing changed must not fail on an empty commit.
    machine.succeed("systemctl start notediscovery-vcs.service")
    machine.succeed(f"{git_bin} -C {notes_dir} rev-list --count HEAD | grep -qx 1")

    # And a change after that lands as the next commit.
    machine.succeed(f"echo 'again' >> {notes_dir}/first.md")
    machine.succeed("systemctl start notediscovery-vcs.service")
    machine.succeed(f"{git_bin} -C {notes_dir} rev-list --count HEAD | grep -qx 2")
  '';
}
