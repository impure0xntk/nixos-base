args@{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# Stubs for the rendered scripts: fake tailscale/wg/wg-quick/curl and
# containerboot so the entrypoint, healthcheck, network and destip
# scripts run end to end without root, a TUN device or a tailnet.
# Assertions are on exit codes, side-effect files and the recorded
# call logs, matching the NixOS module contract in tailguard/default.nix.
let
  stubOverlay =
    final: prev: {
      my = (prev.my or { }) // {
        tailguard = final.writeShellScriptBin "tailguard" ''
          echo "tailguard stub"
        '';
      };
    };

  mkEvaluated =
    extra:
    nixpkgs.lib.nixosSystem {
      inherit system;
      specialArgs = {
        lib = builtins.removeAttrs lib [ "system" ];
        inherit (self) inputs;
      };
      modules = [
        self.nixosModules.${system}.mySystemModules
        (
          {
            nixpkgs.overlays = [ stubOverlay ];
            boot.loader.grub.enable = lib.mkForce false;
            fileSystems."/".device = lib.mkForce "/dev/disk/by-label/nixos";
            fileSystems."/".fsType = lib.mkForce "ext4";
            users.allowNoPasswordLogin = lib.mkForce true;
            my.system.core.mutableSystem = true;
          }
          // extra
        )
      ];
    };

  testPeerKey = "dGVzdHB1YmxpY2tleXRlc3RwdWJsaWNrZXl0ZXN0cHVibGlja2V5=/";

  enabled = mkEvaluated {
    my.system.management.agent = {
      enable = true;
      vpn = {
        enable = true;
        address = "100.64.0.2/32";
        port = 51820;
        peers = [
          {
            publicKey = testPeerKey;
            allowedIPs = [ "100.64.0.2/32" ];
          }
        ];
        tailguard = {
          enable = true;
          webuiPort = 18080;
        };
      };
    };
  };

  disabled = mkEvaluated {
    my.system.management.agent = {
      enable = true;
      vpn.enable = true;
    };
  };

  enabledCfg = enabled.config;
  unit = enabledCfg.systemd.services.tailguard or null;
  netUnit = enabledCfg.systemd.services.tailguard-network or null;
  destIpUnit = enabledCfg.systemd.services.tailguard-destip or null;
  reresolveUnit = enabledCfg.systemd.services.tailguard-reresolve or null;
  timer = enabledCfg.systemd.timers.tailguard-reresolve or null;
  serviceConfig = if unit != null then unit.serviceConfig else { };

  assertions = [
    (lib.assertMsg (unit != null) "tailguard: tailguard.service must exist when enabled")
    (lib.assertMsg
      (unit != null && lib.elem "multi-user.target" unit.wantedBy)
      "tailguard: tailguard.service must be wanted by multi-user.target")
    (lib.assertMsg
      (serviceConfig.AmbientCapabilities or [ ] == [ "CAP_NET_ADMIN" "CAP_NET_RAW" ])
      "tailguard: AmbientCapabilities must grant NET_ADMIN and NET_RAW")
    # No DeviceAllow: WSL has no /dev/net/tun, so allowing it makes
    # systemd fail the unit with 226/NAMESPACE. Check the TUN path is
    # not required; tailscaled falls back to userspace when absent.
    (lib.assertMsg
      (!lib.elem "/dev/net/tun" (serviceConfig.DeviceAllow or [ ]))
      "tailguard: DeviceAllow must not require /dev/net/tun (226/NAMESPACE on WSL)")
    (lib.assertMsg
      (!lib.elem "/etc/wireguard" (serviceConfig.ReadWritePaths or [ ])
        && !lib.elem "/var/run/tailscale" (serviceConfig.ReadWritePaths or [ ]))
      "tailguard: ReadWritePaths must only list paths that exist at unit start")
    # The real home-desktop build evaluated to ReadWritePaths without
    # /etc/wireguard but with /var/run/tailscale, so assert exact set.
    (lib.assertMsg
      (lib.sort (x: y: x < y) (serviceConfig.ReadWritePaths or [ ])
        == lib.sort (x: y: x < y) [
          "/run/tailguard"
          "/run/tailguard/wireguard"
          "/var/lib/tailguard"
          "/etc/resolv.conf"
        ])
      "tailguard: ReadWritePaths must be exactly the paths created by tmpfiles/systemd")
    # wg-quick rejects *File key lines, so tailguard-run inlines them;
    # the key files must be readable (BindReadOnlyPaths; systemd has no
    # ReadPaths key) or the service fails with 226/NAMESPACE before
    # wg-quick even runs.
    (lib.assertMsg
      (lib.elem "/etc/wireguard/private.key" (serviceConfig.BindReadOnlyPaths or [ ]))
      "tailguard: privateKeyFile must be readable (BindReadOnlyPaths) for key inlining")
    (lib.assertMsg
      ((unit.environment or { }).WG_DEVICE or "" == "wg0")
      "tailguard: WG_DEVICE must default to wg0")
    (lib.assertMsg
      ((unit.environment or { }).TS_DEVICE or "" == "tailscale0")
      "tailguard: TS_DEVICE must default to tailscale0")
    (lib.assertMsg
      ((unit.environment or { }).TG_WEBUI_PORT or "" == "18080")
      "tailguard: TG_WEBUI_PORT must be exported when webuiPort is set")
    (lib.assertMsg
      ((serviceConfig.ExecStart or "") != ""
        && lib.hasInfix "tailguard-run" serviceConfig.ExecStart)
      "tailguard: ExecStart must run the config-installing wrapper")
    (lib.assertMsg
      (netUnit != null
        && lib.elem "tailguard.service" netUnit.after
        && lib.hasInfix "tailguard-network" (netUnit.serviceConfig.ExecStart or "")
        && lib.elem "CAP_NET_ADMIN" (netUnit.serviceConfig.AmbientCapabilities or [ ]))
      "tailguard: tailguard-network must run after tailguard with NET_ADMIN")
    (lib.assertMsg
      (destIpUnit != null
        && lib.elem "tailguard.service" destIpUnit.after
        && lib.hasInfix "tailguard-destip" (destIpUnit.serviceConfig.ExecStart or ""))
      "tailguard: tailguard-destip must run after tailguard")
    (lib.assertMsg
      (reresolveUnit != null
        && lib.hasInfix "tailguard-reresolve wg0" (reresolveUnit.serviceConfig.ExecStart or ""))
      "tailguard: reresolve service must call tailguard-reresolve with device")
    (lib.assertMsg
      (timer != null
        && (timer.timerConfig.Unit or "") == "tailguard-reresolve.service"
        && lib.elem "timers.target" timer.wantedBy)
      "tailguard: reresolve timer must target reresolve service")
    (lib.assertMsg
      (builtins.elem 41641 (enabledCfg.networking.firewall.allowedUDPPorts or [ ]))
      "tailguard: tailscale UDP port must be opened")
    (lib.assertMsg
      (!(enabledCfg.networking.wireguard.enable or false))
      "tailguard: plain wg-quick units must stay off when tailguard owns the device")
    # wg-quick needs wireguard-tools on PATH at runtime even though
    # networking.wireguard is off; verify the tools are installed.
    (lib.assertMsg
      (lib.elem pkgs.wireguard-tools enabledCfg.environment.systemPackages)
      "tailguard: wireguard-tools must be installed for wg-quick at runtime")
    (lib.assertMsg
      (!(disabled.config.systemd.services ? tailguard)
        && !(disabled.config.systemd.services ? tailguard-network)
        && !(disabled.config.systemd.services ? tailguard-destip)
        && !(disabled.config.systemd.services ? tailguard-reresolve)
        && !(disabled.config.systemd.timers ? tailguard-reresolve))
      "tailguard: units must stay absent while tailguard is disabled")
  ];

  # ---- script behaviour stubs -------------------------------------
  # Fake binaries record argv to $LOG and answer canned output.
  # The entrypoint/network/destip modules under test are the real
  # rendered scripts from tailguard/default.nix (via the ExecStart paths).
  mkStub =
    name: body:
    pkgs.writeShellScriptBin name ''
      printf '%s %s\n' "${name}" "$*" >> "$LOG"
      ${body}
    '';

  fakeTailscale = mkStub "tailscale" ''
    if [ "$1" = "--socket=STUBSOCK" ] || [ "''${1##--socket=}" != "$1" ]; then :; fi
    case "$*" in
      *"--socket="*" ip -4"*) printf '100.64.0.2\n' ;;
      *"--socket="*" ip -6"*) printf 'fd7a:115c:a1e0::2\n' ;;
      *"--socket="*" set "*) : ;;
      *" ip -4"*) printf '100.64.0.2\n' ;;
      *" ip -6"*) printf 'fd7a:115c:a1e0::2\n' ;;
      *) : ;;
    esac
  '';

  fakeWg = mkStub "wg" ''
    case "$*" in
      *"show "*" listen-port") printf '51820\n' ;;
      *"show "*" fwmark") printf '51820\n' ;;
      *"show "*" allowed-ips") printf 'peerkey\t10.0.0.0/24,100.64.0.2/0\n' ;;
      *"show "*" latest-handshakes") printf 'peerkey\t0\n' ;;
      *) : ;;
    esac
  '';
  # network script builds @wireguardTools@/bin/wg, so pass the store
  # path rather than the executable path.
  fakeWgPkg = fakeWg;

  fakeWgQuick = mkStub "wg-quick" ":";

  fakeContainerboot = mkStub "containerboot" ''
    printf 'containerboot-ran\n' >> "$MARKER"
  '';

  fakeCurlOk = mkStub "curl" ''
    printf '200'
  '';

  fakeCurlFail = mkStub "curl" ''
    printf '500'
  '';

  fakeTgdaemon = mkStub "tgdaemon-webui" ":";

  # Scripts under test are built from the module sources with stub
  # tool paths so no root or network device is required offline.
  # Directory values are fixed absolute paths; scriptChecks creates
  # them before running.
  tgStubStateDir = "/tmp/tailguard-test-state";
  tgStubWgConfDir = "/tmp/tailguard-test-wgconf";
  tgStubSocketDir = "/tmp/tailguard-test-sock";
  tgModuleDir = ../../../modules/management/tailguard;
  tgEntrySrc = tgModuleDir + "/entrypoint.sh";
  tgHealthSrc = tgModuleDir + "/healthcheck.sh";
  tgDestipSrc = tgModuleDir + "/destip.sh";
  tgNetworkSrc = tgModuleDir + "/network.sh";
  tgReresolveSrc = tgModuleDir + "/reresolve.sh";

  mkExec = drv:
    drv.overrideAttrs (_: {
      postInstall = ''
        install -m 0555 "$out" "$out.executable"
        mv "$out.executable" "$out"
      '';
    });

  healthcheckOk = mkExec (pkgs.replaceVars tgHealthSrc {
    tgStateDir = tgStubStateDir;
    curl = lib.getExe fakeCurlOk;
    coreutils = "${pkgs.coreutils}";
    sh = lib.getExe pkgs.bash;
  });

  healthcheckFail = mkExec (pkgs.replaceVars tgHealthSrc {
    tgStateDir = tgStubStateDir;
    curl = lib.getExe fakeCurlFail;
    coreutils = "${pkgs.coreutils}";
    sh = lib.getExe pkgs.bash;
  });

  destip = mkExec (pkgs.replaceVars tgDestipSrc {
    tgSocketPath = "${tgStubSocketDir}/tailscale.sock";
    tgDestIps = "100.64.0.2,2001:db8::1";
    tailscale = lib.getExe fakeTailscale;
    ipcalc = lib.getExe pkgs.ipcalc;
    iptables = lib.getExe (mkStub "iptables" "");
    ip6tables = lib.getExe (mkStub "ip6tables" "");
    coreutils = "${pkgs.coreutils}";
    gnused = "${pkgs.gnused}";
  });

  reresolve = mkExec (pkgs.replaceVars tgReresolveSrc {
    tgWgConfDir = tgStubWgConfDir;
    reresolveDns = lib.getExe (mkStub "reresolve-dns" "");
  });

  network = mkExec (pkgs.replaceVars tgNetworkSrc {
    tgWireguardDevice = "wg0";
    tgTailscaleDevice = "tailscale0";
    tgIsolatePeers = "0";
    tgExposeHost = "0";
    tgWebuiPort = "";
    tgNameservers = "100.64.0.2";
    iproute2 = "${mkStub "ip-stub" ""}";
    iptables = "${mkStub "iptables" ""}";
    ethtool = "${mkStub "ethtool" ""}";
    openresolv = "${mkStub "resolvconf" ""}";
    wireguardTools = "${fakeWgPkg}";
    ipcalc = lib.getExe pkgs.ipcalc;
    coreutils = "${pkgs.coreutils}";
    gnused = "${pkgs.gnused}";
    gnugrep = "${pkgs.gnugrep}";
  });

  # Entrypoint with the real healthcheck wired in.
  entrypointWithHealth = mkExec (pkgs.replaceVars tgEntrySrc {
    tgStateDir = tgStubStateDir;
    tgWgConfDir = tgStubWgConfDir;
    tgSocketDir = tgStubSocketDir;
    wgQuick = lib.getExe fakeWgQuick;
    wg = lib.getExe fakeWg;
    ipcalc = lib.getExe pkgs.ipcalc;
    grep = lib.getExe pkgs.gnugrep;
    gnused = "${pkgs.gnused}";
    coreutils = "${pkgs.coreutils}";
    tailscale = lib.getExe fakeTailscale;
    tgdaemonWebui = lib.getExe fakeTgdaemon;
    containerboot = lib.getExe fakeContainerboot;
    healthcheck = healthcheckOk;
  });

  shellcheckRun = pkgs.runCommand "tailguard-shellcheck" { } ''
    ${lib.getExe pkgs.shellcheck} --shell=sh --severity=warning ${tgEntrySrc} ${tgHealthSrc} ${tgDestipSrc} ${tgNetworkSrc} ${tgReresolveSrc}
    echo ok > $out
  '';

  scriptChecks = pkgs.runCommand "tailguard-script-test" { } ''
    set -u
    SH="${pkgs.bash}/bin/sh"
    STATE="${tgStubStateDir}"
    WGCONF="${tgStubWgConfDir}"
    SOCK="${tgStubSocketDir}"
    rm -rf "$STATE" "$WGCONF" "$SOCK"
    mkdir -p "$STATE" "$WGCONF" "$SOCK"
    printf '[Interface]\n' > "$WGCONF/wg0.conf"
    export LOG=$TMPDIR/calls.log MARKER=$TMPDIR/markers.log
    : > "$LOG"; : > "$MARKER"

    fail=0
    rc=0
    check() {
      desc="$1"; shift
      if "$@"; then printf 'ok %s\n' "$desc"; else printf 'FAIL %s\n' "$desc"; fail=1; fi
    }
    run_entry() {
      if env -i PATH=$TMPDIR LOG="$LOG" MARKER="$MARKER" "$@" ${entrypointWithHealth} >/dev/null 2>&1; then
        rc=0
      else
        rc=$?
      fi
    }

    # 1. No optional env: defaults apply, containerboot is exec'd.
    : > "$LOG"; : > "$MARKER"; rm -f "$STATE/.startup-epoch"
    env -i PATH=$TMPDIR LOG="$LOG" MARKER="$MARKER" \
      ${entrypointWithHealth} >/dev/null 2>&1
    rc=$?
    check "entrypoint(no-env) exits 0" test "$rc" -eq 0
    check "entrypoint(no-env) writes startup epoch" test -f "$STATE/.startup-epoch"
    check "entrypoint(no-env) execs containerboot" grep -q containerboot-ran "$MARKER"

    # 2. Invalid TG_WEBUI_PORT is rejected before wg up.
    : > "$LOG"
    run_entry TG_WEBUI_PORT=99999
    check "entrypoint(bad-port) exits nonzero" test "$rc" -ne 0
    check "entrypoint(bad-port) never runs wg-quick" \
      test "$(grep -c wg-quick "$LOG" || true)" = 0

    # 3. Valid TG_WEBUI_PORT starts tgdaemon-webui.
    : > "$LOG"
    run_entry TG_WEBUI_PORT=18080
    check "entrypoint(webui) exits 0" test "$rc" -eq 0
    check "entrypoint(webui) starts tgdaemon-webui" grep -q tgdaemon-webui "$LOG"

    # 4. Missing wg conf fails fast (env override of WG device).
    : > "$LOG"
    rc=0; env -i PATH=$TMPDIR LOG="$LOG" MARKER="$MARKER" \
      WG_DEVICE=nonexistent ${entrypointWithHealth} >/dev/null 2>&1 || rc=$?
    check "entrypoint(missing-conf) exits nonzero" test "$rc" -ne 0

    # 5. TS_DEST_IP validation: dup family and garbage rejected.
    run_entry TS_DEST_IP="100.64.0.2,100.64.0.2"
    check "entrypoint(dup-ts-dest-ip-v4) exits nonzero" test "$rc" -ne 0
    run_entry TS_DEST_IP="not-an-ip"
    check "entrypoint(garbage-ts-dest-ip) exits nonzero" test "$rc" -ne 0
    run_entry TS_DEST_IP="100.64.0.2,2001:db8::1"
    check "entrypoint(valid-ts-dest-ip) exits 0" test "$rc" -eq 0

    # 6. Client mode advertises no exit node; server mode does.
    : > "$LOG"
    run_entry TG_CLIENT_MODE=1
    check "entrypoint(client-mode) exits 0" test "$rc" -eq 0
    check "entrypoint(client-mode) no advertise-exit-node" \
      test "$(grep -c advertise-exit-node "$LOG" || true)" = 0

    grepq() { grep -q "$1" "$2"; }
    # 7. Healthcheck: 200 writes epoch and runs delayed script.
    mkdir -p "$STATE"
    printf '%s\n' "echo delayed-ran >> $STATE/delayed.marker" \
      > "$STATE/.delayed-script.sh"
    rm -f "$STATE/.healthy-epoch" "$STATE/delayed.marker"
    rc=0; env -i PATH=$TMPDIR LOG="$LOG" MARKER="$MARKER" ${healthcheckOk} || rc=$?
    check "healthcheck(ok) exits 0" test "$rc" -eq 0
    check "healthcheck(ok) writes healthy epoch" test -f "$STATE/.healthy-epoch"
    check "healthcheck(ok) runs delayed script" test -f "$STATE/delayed.marker"
    check "healthcheck(ok) removes delayed script" \
      test ! -e "$STATE/.delayed-script.sh"

    # 8. Healthcheck: non-200 removes epoch and skips delayed script.
    printf '123\n' > "$STATE/.healthy-epoch"
    printf '%s\n' "echo x" > "$STATE/.delayed-script.sh"
    rc=0; env -i PATH=$TMPDIR LOG="$LOG" MARKER="$MARKER" ${healthcheckFail} || rc=$?
    check "healthcheck(fail) exits nonzero" test "$rc" -ne 0
    check "healthcheck(fail) removes healthy epoch" \
      test ! -e "$STATE/.healthy-epoch"
    check "healthcheck(fail) keeps delayed script" \
      test -f "$STATE/.delayed-script.sh"

    # 9. destip: DNAT rules recorded for both families.
    : > "$LOG"
    env -i PATH=$TMPDIR LOG="$LOG" MARKER="$MARKER" ${destip} >/dev/null 2>&1
    rc=$?
    check "destip exits 0" test "$rc" -eq 0
    check "destip adds v4 DNAT" grep -q "iptables.*DNAT.*100.64.0.2" "$LOG"
    check "destip adds v6 DNAT" grep -q "ip6tables.*DNAT.*2001:db8::1" "$LOG"

    # 10. reresolve wrapper passes the conf path through.
    : > "$LOG"
    rc=0; env -i PATH=$TMPDIR LOG="$LOG" MARKER="$MARKER" ${reresolve} wg0 || rc=$?
    check "reresolve exits 0" test "$rc" -eq 0
    check "reresolve targets wg0.conf" grep -q "wg0.conf" "$LOG"
    rc=0; env -i PATH=$TMPDIR LOG="$LOG" MARKER="$MARKER" ${reresolve} >/dev/null 2>&1 || rc=$?
    check "reresolve(no-arg) exits nonzero" test "$rc" -ne 0

    # 11. Network script runs end to end with stubbed tools.
    : > "$LOG"
    env -i PATH=$TMPDIR LOG="$LOG" MARKER="$MARKER" ${network} >/dev/null 2>&1
    rc=$?
    check "network exits 0" test "$rc" -eq 0
    check "network creates tg-input chain" grep -q "tg-input" "$LOG"
    check "network enforces INPUT" grep -q "INPUT.*tg-input" "$LOG"

    if [ "$fail" -ne 0 ]; then
      echo "tailguard script checks FAILED" >&2
      exit 1
    fi
    echo "tailguard script checks passed" > $out
  '';
in
  lib.throwIfNot (lib.all (a: a) assertions) "tailguard assertions failed" (
    pkgs.runCommand "management-tailguard-config-test"
      {
        nativeBuildInputs = [ pkgs.coreutils ];
        inherit scriptChecks shellcheckRun;
      }
      ''
        test -n "${enabledCfg.system.build.toplevel}"
        cat "$scriptChecks" >> $out
        cat "$shellcheckRun" >> $out
      ''
  )
