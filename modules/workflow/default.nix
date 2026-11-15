# How to install community nodes:
# * Follow https://docs.n8n.io/integrations/community-nodes/installation/manual-install/
# * Note: cannot install from GUI, (and some nodes cannot install from nix derivation and N8N_CUSTOM_EXTENSIONS)
{ config, pkgs, lib, ... }:
let
  cfg = config.my.system.workflow;

  # package = pkgs.multiverse.versions.n8n."2.39.6" # Pinned: build is too long
  package = pkgs.stable.n8n;
in {
  options.my.system.workflow = {
    enable = lib.mkEnableOption "Whether to enable workflow daemon.";
    host = lib.mkOption {
      type = lib.types.str;
      description = "Host for workflow server.";
      default = "127.0.0.1";
    };
    port = lib.mkOption {
      type = lib.types.port;
      description = "Port for workflow server.";
      default = 5678;
    };
  };

  config = lib.mkIf cfg.enable {
    services.n8n = {
      enable = true;
      inherit package;
      environment = rec {
        N8N_HOST = cfg.host;
        N8N_PORT = toString cfg.port;
        N8N_PROTOCOL = "http";
        N8N_RUNNERS_ENABLED = "true";
        NODE_FUNCTION_ALLOW_EXTERNAL = "true";
        WEBHOOK_URL = "${N8N_PROTOCOL}://${N8N_HOST}:${N8N_PORT}";
        NODE_ENV = "production";
        N8N_DIAGNOSTICS_ENABLED = false;
      };
    };
  };
}
