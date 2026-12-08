{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# ai/bot wraps services.hermes-agent from the hermes-agent flake input,
# which nixos-base does not carry itself (machines pass the root flake
# inputs as specialArgs). Stand in a minimal hermes-agent module so the
# test proves the bot module's own wiring: the enable gate and the
# settings merge into services.hermes-agent.
let
  hermesStubModule = { config, ... }: {
    options.services.hermes-agent = {
      enable = lib.mkEnableOption "hermes-agent stub";
      environment = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
      };
      environmentFiles = lib.mkOption {
        type = lib.types.listOf lib.types.path;
        default = [ ];
      };
      settings = lib.mkOption {
        type = lib.types.attrs;
        default = { };
      };
    };
    config = lib.mkIf config.services.hermes-agent.enable {
      systemd.services.hermes-agent = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = "${pkgs.coreutils}/bin/true";
          Environment = lib.mapAttrsToList (n: v: "${n}=${v}") config.services.hermes-agent.environment;
        }
        // lib.optionalAttrs (config.services.hermes-agent.environmentFiles != [ ]) {
          EnvironmentFile = config.services.hermes-agent.environmentFiles;
        };
      };
    };
  };
  hermesStubInputs = {
    hermes-agent.nixosModules.default = hermesStubModule;
  };
in
pkgs.testers.runNixOSTest {
  name = "ai-bot";

  node.specialArgs = {
    inherit lib;
    inputs = hermesStubInputs;
  };

  nodes.machine = { ... }: {
    imports = [
      self.nixosModules.${system}.mySystemModules
      ../../../modules/ai/bot
    ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.ai.bot = {
      enable = true;
      settings.environment = {
        HERMES_ACCEPT_HOOKS = "1";
      };
    };
  };

  nodes.botOff = { ... }: {
    imports = [
      self.nixosModules.${system}.mySystemModules
      ../../../modules/ai/bot
    ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_until_succeeds("systemctl list-unit-files hermes-agent.service | grep -q hermes-agent.service")
    machine.succeed("systemctl is-enabled hermes-agent.service | grep -q enabled")
    # settings merge reaches services.hermes-agent environment.
    machine.succeed("systemctl show hermes-agent -p Environment | grep -q 'HERMES_ACCEPT_HOOKS=1'")

    botOff.start()
    botOff.fail("systemctl is-active --quiet hermes-agent.service")
    botOff.succeed("systemctl show hermes-agent -p Environment | grep -q 'HERMES_ACCEPT_HOOKS' && exit 1 || exit 0")
  '';
}
