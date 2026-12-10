# NixOS Base Module Test Plan

## 1. Current Status Analysis
- Existing test artifacts:
  - `tests/modules/earlyoom.nix`: Dedicated test suite for the `earlyoom` module
  - `tests/modules/default.nix`: Base VM configuration reused across test suites
- Testing framework: `nixpkgs.lib.nixosTest` for isolated NixOS VM validation
- Standard test structure (derived from `earlyoom.nix`):
  - `name`: Descriptive identifier for the test suite
  - `nodes`: VM configuration section to enable and parameterize the target module
  - `testScript`: Validation logic using `machine.succeed()` (expects exit code 0) and `machine.fail()` (expects non-zero exit code) to verify service state, configuration, and binary availability

## 2. Target Modules
Total: 39 modules (excluding `modules/ai/litellm/models/` subdirectory):
1. `modules/ai/NanoProxy.nix`
2. `modules/ai/bot/default.nix`
3. `modules/ai/compression.nix`
4. `modules/ai/default.nix`
5. `modules/ai/local.nix`
6. `modules/auth/default.nix`
7. `modules/bookmark/default.nix`
8. `modules/certs/default.nix`
9. `modules/chat/default.nix`
10. `modules/clipboard/default.nix`
11. `modules/core/default.nix`
12. `modules/core/memory-management.nix`
13. `modules/core/minimal.nix`
14. `modules/core/ntp.nix`
15. `modules/desktop/autologin/default.nix`
16. `modules/desktop/common/default.nix`
17. `modules/desktop/rdp/default.nix`
18. `modules/develop/common/default.nix`
19. `modules/develop/default.nix`
20. `modules/develop/nix/default.nix`
21. `modules/dns/default.nix`
22. `modules/gpu/default.nix`
23. `modules/management/agent.nix`
24. `modules/management/manager.nix`
25. `modules/mcp/default.nix`
26. `modules/mcp/hub.nix`
27. `modules/mcp/preset-servers.nix`
28. `modules/mcp/tunnel.nix`
28. `modules/memo/default.nix`
29. `modules/platform-config/default.nix`
30. `modules/reverse-proxy/default.nix`
31. `modules/rss-feed/default.nix`
32. `modules/secrets-store/default.nix`
33. `modules/security/STIG.nix`
34. `modules/security/default.nix`
35. `modules/security/lynis-recommendations.nix`
36. `modules/task-management/default.nix`
37. `modules/virtualisation/default.nix`
38. `modules/virtualisation/docker/default.nix`
39. `modules/worklog/default.nix`

## 3. Test Structure Template
All new tests must follow the pattern established in `tests/modules/earlyoom.nix`:
```nix
{ nixpkgs, pkgs, lib, system, self, ... }:

pkgs.testers.runNixOSTest {
  name = "<module>-module-tests";

  node.specialArgs = {
    inherit lib;
  };
  nodes.machine = { config, lib, pkgs, ... }: {
    imports = [
      self.nixosModules.${system}.mySystemModules
    ];
    # Enable and configure target module
    <module.config.path> = {
      enable = true;
      # Add module-specific test configuration here
    };
  };
  testScript = ''
    machine.start()
    # 1. Verify service is active when enabled
    machine.succeed("systemctl is-active --quiet <service-name>.service")
    # 2. Verify packaged binaries exist in PATH
    machine.succeed("which <binary-name>")
    # 3. Verify user configuration is applied
    machine.succeed("systemctl cat <service-name>.service | grep -qE '<expected-config-pattern>'")
    # 4. Verify conflicting services are disabled (if applicable)
    machine.fail("systemctl is-active --quiet <conflicting-service>.service")
  '';
}
```

## 4. Mandatory Test Coverage
Every module test must validate at minimum:
1. Service state: Confirm the module's systemd service starts successfully when enabled
2. Binary availability: Confirm the module's packaged executables are present in the system PATH
3. Configuration correctness: Verify user-specified options are reflected in generated configs/services
4. Conflict resolution: Confirm the module disables conflicting services where applicable
5. Negative case: Verify the service does not run when the module is disabled

## 5. Prioritized Implementation Roadmap
Tests will be rolled out in order of module criticality:

### Phase 1: Core System Modules (Highest Priority)
- `modules/core/ntp.nix`: NTP sync verification and configuration validation
- `modules/core/memory-management.nix`: Memory tuning parameter checks
- `modules/core/default.nix`: Base core module functionality
- `modules/core/minimal.nix`: Minimal system boot verification

### Phase 2: Virtualisation & Container Modules
- `modules/virtualisation/docker/default.nix`: Docker service and basic container operations
- `modules/virtualisation/default.nix`: Base virtualisation settings
- `modules/virtualisation/incus/default.nix`: Incus service and instance management

### Phase 3: Security Modules
- `modules/security/crypto.nix`: Done, see `tests/modules/security/crypto.nix`
- `modules/security/default.nix`: Base security hardening checks
- `modules/security/STIG.nix`: STIG compliance configuration validation
- `modules/security/lynis-recommendations.nix`: Lynis hardening rule verification
- `modules/secrets-store/default.nix`: Encrypted secrets storage functionality

### Phase 4: AI & MCP Modules
- `modules/ai/default.nix`: Base AI module configuration
- `modules/ai/local.nix`: Local LLM service availability
- `modules/ai/NanoProxy.nix`: NanoProxy service validation
- `modules/mcp/default.nix`: MCP server module base functionality
- `modules/mcp/hub.nix`: MCP hub service verification
- `modules/mcp/preset-servers.nix`: Preset MCP server deployments
- `modules/mcp/tunnel.nix`: OpenAI tunnel-client service verification

### Phase 5: Desktop & Development Modules
- `modules/desktop/default.nix`: Base desktop environment configuration
- `modules/desktop/common/default.nix`: Common desktop settings validation
- `modules/desktop/autologin/default.nix`: Autologin functionality
- `modules/desktop/rdp/default.nix`: RDP service availability
- `modules/develop/default.nix`: Base development toolchain verification
- `modules/develop/common/default.nix`: Common development settings
- `modules/develop/nix/default.nix`: Nix development environment checks

### Phase 6: Utility Modules
- `modules/dns/default.nix`: DNS configuration validation
- `modules/reverse-proxy/default.nix`: Reverse proxy service verification
- `modules/rss-feed/default.nix`: RSS feed service functionality
- `modules/task-management/default.nix`: Task management service checks
- `modules/clipboard/default.nix`: Cross-device clipboard sync
- `modules/chat/default.nix`: Chat service availability
- `modules/memo/default.nix`: Memo service functionality
- `modules/worklog/default.nix`: Worklog service verification
- `modules/bookmark/default.nix`: Bookmark management checks
- `modules/certs/default.nix`: Certificate management validation
- `modules/auth/default.nix`: Authentication settings verification
- `modules/platform-config/default.nix`: Platform-specific configuration
- `modules/gpu/default.nix`: GPU acceleration settings
- `modules/cloud/oci/default.nix` (Oracle Cloud Agent) + `modules/cloud/oci/bastion.nix` (OCI Bastion): covered by `tests/modules/cloud/oci.nix` (bastion node + agent-only negative node)
- `modules/management/agent.nix`: Management agent service
- `modules/management/manager.nix`: Management manager service
- `modules/ai/bot/default.nix`: AI bot service verification
- `modules/ai/compression.nix`: AI compression settings validation

## 6. References
- Example test implementation: `tests/modules/earlyoom.nix`
- NixOS test driver documentation: https://nixos.org/manual/nixos/stable/#sec-nixos-test-driver
- Module configuration reference: Individual module files under `modules/` for testable options


## 7. Coverage Map (module -> checks key)

Every `.nix` file under `modules/` and `platform/` is covered by the
checks key listed here (run with `nix build .#checks.<system>.<key>` from
`submodules/nixos-base`). Index files (`cloud/default.nix`,
`desktop/default.nix`, `develop/default.nix`) have no logic of their
own and are covered through the sub-modules they import.

| Module file | Check key |
|---|---|
| `modules/ai/bot/default.nix` | `ai-bot` (imports the module directly with a stubbed hermes-agent input) |
| `modules/ai/compression.nix` | `ai-compression` |
| `modules/ai/content-moderation.nix` | `ai-content-moderation` |
| `modules/ai/default.nix` (+ `ai/local.nix`, `ai/litellm/models.nix`) | `ai-default` |
| `modules/auth/default.nix` | `auth-authelia` |
| `modules/bookmark/default.nix` | `bookmark-karakeep` |
| `modules/certs/default.nix` | `certs-default` |
| `modules/chat/default.nix` | `chat-tuwunel` |
| `modules/clipboard/default.nix` | `clipboard-clipcascade` (stubbed `pkgs.my.clipcascade-server`) |
| `modules/cloud/default.nix` | index only; covered via `cloud-oci-agent` |
| `modules/cloud/oci/bastion.nix` + `oci/default.nix` + `oci/oracle-cloud-agent.nix` | `cloud-oci-agent` |
| `modules/core/default.nix` | `core-default` |
| `modules/core/memory-management.nix` | `core-memory-management2` |
| `modules/core/minimal.nix` | `core-minimal2` |
| `modules/core/ntp.nix` | `core-ntp` |
| `modules/desktop/default.nix` | index only; covered via `desktop-common`/`desktop-autologin`/`desktop-rdp` |
| `modules/desktop/autologin/default.nix` | `desktop-autologin` |
| `modules/desktop/common/default.nix` | `desktop-common` |
| `modules/desktop/rdp/default.nix` | `desktop-rdp` |
| `modules/develop/default.nix` | index only; covered via `develop-nix`/`develop-common` |
| `modules/develop/common/default.nix` | `develop-common` |
| `modules/develop/nix/default.nix` | `develop-nix` |
| `modules/dns/default.nix` | `dns-blocky` |
| `modules/environments/default.nix` | `environments-default` |
| `modules/gpu/default.nix` | `gpu-nvidia` |
| `modules/home-management/default.nix` | `home-management-homebox` |
| `modules/knowledgebase/default.nix` | `knowledgebase-notediscovery` |
| `modules/lint/default.nix` | `lint-languagetool` |
| `modules/locales/default.nix` | `locales-default` |
| `modules/management/agent.nix` | `management-agent` |
| `modules/management/default.nix` | `management-agent` + `management-manager` (options) |
| `modules/management/manager.nix` | `management-manager` |
| `modules/mcp/default.nix` | `mcp-preset-servers` |
| `modules/mcp/hub.nix` | `mcp-hub` |
| `modules/mcp/nix-sandbox-mcp/flake.nix` | `mcp-nix-sandbox-flake` (evaluation check) |
| `modules/mcp/preset-servers.nix` | `mcp-preset-servers` |
| `modules/mcp/tunnel.nix` | `mcp-tunnel-client` |
| `modules/memo/default.nix` | `memo-memos` |
| `modules/networks/default.nix` | `networks-default` |
| `modules/notification/default.nix` | `notification-gotify` |
| `modules/platform-config/default.nix` | `platform-config-default` |
| `modules/reverse-proxy/default.nix` | `reverse-proxy-caddy` |
| `modules/rss-feed/default.nix` | `rss-feed-miniflux` |
| `modules/secrets-store/default.nix` | `secrets-store-sops` |
| `modules/security/STIG.nix` | `security-stig` |
| `modules/security/clamav/default.nix` + `clamav/excludes/vscode.nix` | `security-clamav` (ExcludePath assertions) |
| `modules/security/crypto.nix` | `security-crypto` |
| `modules/security/default.nix` | `security-default` |
| `modules/task-management/default.nix` | `task-management-vikunja` |
| `modules/users/default.nix` | `users-default` |
| `modules/virtualisation/default.nix` (+ `docker/`, `incus/`) | `virtualisation-default` |
| `modules/web-search/default.nix` | `web-search-searxng` |
| `modules/workflow/default.nix` | `workflow-n8n` |
| `modules/worklog/default.nix` | `worklog-wakapi` |
| `platform/native-linux/default.nix` | `platform-native-linux` |
| `platform/nspawn/default.nix` | `platform-nspawn` (evaluation check; a container boot cannot run in QEMU) |
| `platform/virtualbox-guest/default.nix` | none - see below |
| `platform/vm/default.nix` | `platform-vm` |
| `platform/wsl/default.nix` | `platform-wsl` (evaluation check; NixOS-WSL disables `boot.initrd`, so the QEMU driver cannot direct-boot a wsl node) |

### `platform/virtualbox-guest`: untestable as written

The platform file imports its image profile through
`<nixpkgs/nixos/modules/virtualisation/virtualbox-image.nix>`. Nix resolves
angle lookups only under `--impure`, and `nix flake check` evaluates checks
purely, so every configuration importing this platform fails during module
evaluation - before any assertion runs. A QEMU VM test is not a way out
either: the guest additions never bind under KVM. Rewriting the lookup inside
the test (reading the platform file, substituting the nixpkgs store path,
importing the rewrite) resolves pure evaluation but still fails, because
`nixpkgs.lib` then has to be merged with the nix-lib `lib` and the `system`
key collides with the `system` option.

`tests/modules/platform-virtualbox-guest/default.nix` therefore keeps only a
comment recording why no test is registered, and the aggregator does not
reference it. Register a check once the platform file takes the profile
through `modulesPath` instead of an angle lookup.

Superseded drafts `tests/modules/core/ntp.nix`, `core/minimal.nix` and
`core/memory-management.nix` stay unregistered in the aggregator; the
registered equivalents are `core-ntp`, `core-minimal2` and
`core-memory-management2`.

