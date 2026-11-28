{ config, lib, pkgs, ... }:
let
  cfg = config.my.system.ai.local;
  cfgAi = config.my.system.ai;
in
{
  options = {
    my.system.ai.local = {
      enable = lib.mkEnableOption "Whether to enable local service.";
      gpu = lib.mkOption {
        type = lib.types.enum [ "none" "cuda" "rocm" "vulkan" ];
        default = "none";
        description = "GPU support for local service.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 11434;
        description = "Port on which local service will listen.";
      };
      host = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1";
        description = "Host interface on which local service will listen.";
      };
      loadModels = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "List of model names to pull at startup.";
      };
      environmentVariables = lib.mkOption {
        type = lib.types.attrs;
        default = { };
        description = "Environment variables to pass to the local service.";
      };
    };
  };

  config = lib.mkIf cfgAi.enable {
    services.ollama = {
      enable = cfg.enable;
      # TODO: refactor package; pkgs is newer and more stable than pkgs.unstable
      package = if cfg.gpu == "cuda" then pkgs.ollama-cuda
        else if cfg.gpu == "rocm" then pkgs.ollama-rocm
        else if cfg.gpu == "vulkan" then pkgs.ollama-vulkan
        else pkgs.ollama;
      port = cfg.port;
      host = cfg.host;
      loadModels = cfg.loadModels;
      syncModels = true;
      environmentVariables = (
        {
          # Default parallelism and keep-alive
          OLLAMA_NUM_PARALLEL = "2";
          OLLAMA_MAX_LOADED_MODELS = "2";
          OLLAMA_KEEP_ALIVE = "1h";

          OLLAMA_FLASH_ATTENTION = "1";
          OLLAMA_KV_CACHE_TYPE = "q8_0";
        }
        // cfg.environmentVariables
      );
    };
    systemd.services.ollama.environment = lib.optionalAttrs ((builtins.hasAttr "wsl" config) && config.wsl.enable) {
      LD_LIBRARY_PATH = "/usr/lib/wsl/lib";
    };
  };
}
