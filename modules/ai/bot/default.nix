{ config, lib, inputs, ... }:
let
  cfg = config.my.system.ai.bot;
in {
  imports = [ inputs.hermes-agent.nixosModules.default ];

  options.my.system.ai.bot = {
    enable = lib.mkEnableOption "Whether to enable Hermes Agent bot.";

    settings = lib.mkOption {
      type = lib.types.attrs;
      default = { };
      description = ''
        Additional settings for Hermes Agent, merged into services.hermes-agent.
        Hermes config.yaml settings go in settings.settings.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.hermes-agent = {
      enable = true;
    } // cfg.settings;
  };
}
