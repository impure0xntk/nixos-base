# Detects and masks secrets in LiteLLM traffic via betterleaks.
# LiteLLM's built-in `hide-secrets` integration is Enterprise-only, so we
# register this upstream project as a custom guardrail instead.
# betterleaks is gitleaks' maintained successor; its v1.x config dialect is the
# gitleaks TOML format, so the package can ship its own default ruleset.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.system.ai.proxy;
  cfgCm = cfg.contentModeration;

  guardrail = cfgCm.package;

  auditLogDir = dirOf cfgCm.auditLogPath;

  # Bundled betterleaks ruleset, published by the package at a stable location:
  # used to extend custom configs so built-in rules (API keys, JWT, ...) stay
  # active when only custom rules are given.
  bundledConfigPath = "${guardrail}/share/litellm-guardrail-secret-mask/betterleaks.toml";

  # If a custom betterleaksConfig is provided, automatically wrap it with
  # `[extend] path` pointing to the bundled config unless an explicit extend
  # is already declared, ensuring built-in rules (API keys, etc.) stay active.
  effectiveBetterleaksConfig =
    if cfgCm.betterleaksConfig == null then
      null
    else if cfgCm.betterleaksConfig ? extend then
      cfgCm.betterleaksConfig
    else
      {
        title = "litellm-secret-mask-extended";
        extend = {
          path = bundledConfigPath;
        } // cfgCm.betterleaksConfig.extend or {};
      }
      // removeAttrs cfgCm.betterleaksConfig [ "extend" ];

  betterleaksConfigPath =
    if effectiveBetterleaksConfig == null then null else lib.my.toToml effectiveBetterleaksConfig;

  # LiteLLM resolves custom guardrails by importing them, so the package must sit
  # in the interpreter that runs litellm; PATH alone is not enough.
  pythonEnv = (pkgs.unstable.python3.withPackages (py: [ guardrail ])).overrideAttrs (_: {
    ignoreCollisions = true;
  });
in
{
  options.my.system.ai.proxy.contentModeration = {
    enable = lib.mkEnableOption "Whether to enable content moderation for the LiteLLM proxy";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.my.litellm-guardrail-secret-mask;
      defaultText = "pkgs.my.litellm-guardrail-secret-mask";
      description = "Package providing the content moderation guardrail.";
    };
    auditLogPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/log/litellm/content-moderation.jsonl";
      description = ''
        Path of the guardrail audit log. It records rule ids only, never the
        secret material itself, so the file is safe to keep next to the service.
      '';
    };
    tokenMode = lib.mkOption {
      type = lib.types.enum [ "reversible" "irreversible" ];
      default = "reversible";
      defaultText = "reversible";
      description = ''
        How detected secrets are replaced. `reversible` keeps the original value
        and masks by substring, emitting a `<SECRET_N>` placeholder that can be
        mapped back. `irreversible` passes `--redact` to betterleaks, which
        flattens `Secret` to the literal `REDACTED`; a lone finding then replaces
        the whole text instead of only the secret.
      '';
    };
    betterleaksConfig = lib.mkOption {
      type = lib.types.nullOr lib.types.attrs;
      default = null;
      description = ''
        Custom betterleaks TOML config as an attrset, rendered to a store path
        and passed as `betterleaks_config`. `null` uses the config bundled with
        the guardrail package, which already declares the generic rules and an
        anchored placeholder allowlist.

        Set this to tighten or extend detection. Prefer anchored allowlist
        regexes (`^...$`): an unanchored pattern also drops a real credential
        that merely contains the placeholder word.
      '';
      example = {
        title = "litellm-secret-mask";
        allowlist = {
          regexes = [ ''^\$\{[A-Z_]+\}$'' ];
        };
        rules = [
          {
            id = "internal-token";
            regex = "internal-[A-Za-z0-9]{20,}";
            keywords = [ "internal-" ];
          }
        ];
      };
    };
  };

  config = lib.mkIf cfgCm.enable {
    services.litellm.environment.PYTHONPATH = "${pythonEnv}/${pythonEnv.sitePackages}";

    systemd.services.litellm.serviceConfig = {
      # compression.nix already hardens the unit with ProtectSystem=strict, so only
      # this path stays writable; without it the audit write is silently dropped.
      ReadWritePaths = [ auditLogDir ];
    };

    # ReadWritePaths only lifts the sandbox for a path that already exists. The
    # audit path here is absolute and need not sit under the litellm state
    # directory, so create it explicitly: StateDirectory takes only names
    # relative to /var/lib and silently ignores an absolute one.
    systemd.services.litellm.preStart = ''
      mkdir -p ${lib.escapeShellArg auditLogDir}
    '';

    my.system.ai.proxy.guardrails = [
      {
        guardrail_name = "content-moderation";
        litellm_params = {
          guardrail = "litellm_guardrail_secret_mask.SecretMaskGuardrail";
          # post_call is required as well: without it responses never get masked,
          # and it is the only hook that sees a streaming chunk.
          mode = [
            "pre_call"
            "post_call"
          ];
          # Required; without it the hooks never run.
          default_on = true;
          on_detection = "mask";
          # reversible keeps the original value and masks by substring, so a
          # single finding redacts only the secret instead of the whole text.
          token_mode = cfgCm.tokenMode;
          scan_scope = "both";
          audit_log_path = cfgCm.auditLogPath;
          # Explicit beats relying on PATH: the service sandbox has no betterleaks.
          betterleaks_binary = lib.getExe pkgs.unstable.betterleaks;
        }
        // lib.optionalAttrs (betterleaksConfigPath != null) {
          betterleaks_config = betterleaksConfigPath;
        };
      }
    ];
  };
}
