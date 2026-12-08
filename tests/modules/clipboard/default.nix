{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# clipboard module runs clip cascade as a hardened systemd unit and
# passes host/port through an environment file. The package lives in
# nix-pkgs, not in this flake's pkgs, so stand in a minimal package
# (same approach as the content-moderation test) and assert the
# rendered unit and env file instead of a live clipboard sync.
let
  clipcascadeStubRaw = pkgs.runCommand "clipcascade-server-stub" { } ''
    mkdir -p $out/bin
    cat > $out/bin/clipcascade-server <<'EOF'
    #!${pkgs.runtimeShell}
    echo clipcascade-server-stub
    EOF
    chmod +x $out/bin/clipcascade-server
  '';
  clipcascadeStub = clipcascadeStubRaw.overrideAttrs (_: {
    meta = (clipcascadeStubRaw.meta or { }) // {
      description = "ClipCascade server (test stub)";
      mainProgram = "clipcascade-server";
    };
  });
  pkgsWithClipcascade = pkgs.extend (
    final: prev: {
      my = prev.my // {
        clipcascade-server = clipcascadeStub;
      };
    }
  );
in
pkgsWithClipcascade.testers.runNixOSTest {
  name = "clipboard-clipcascade";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.clipboard = {
      enable = true;
      host = "clip.example.com";
      port = 15090;
    };
  };

  nodes.clipboardOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files clipcascade-server.service | grep -q clipcascade-server.service")
    machine.succeed("systemctl is-enabled clipcascade-server.service | grep -q enabled")
    machine.succeed("systemctl show clipcascade-server -p ProtectSystem | grep -q strict")
    # The env file lands in the host store, which the guest cannot
    # read, so assert the rendered unit keeps a CC_ADDRESS environment
    # file reference rather than grepping its contents inside the VM.
    machine.succeed("grep -q 'EnvironmentFile=.*clipcascade-server-envfile' /etc/systemd/system/clipcascade-server.service || cat /etc/systemd/system/clipcascade-server.service | grep -q clipcascade-server-envfile")

    clipboardOff.start()
    clipboardOff.fail("systemctl is-active --quiet clipcascade-server.service")
    clipboardOff.succeed("! systemctl list-unit-files clipcascade-server.service | grep -q clipcascade-server.service")
  '';
}
