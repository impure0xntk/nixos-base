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
      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.runCommand "hermes-agent-stub" { } "";
      };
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
      user = lib.mkOption {
        type = lib.types.str;
        default = "hermes";
      };
      group = lib.mkOption {
        type = lib.types.str;
        default = "hermes";
      };
      stateDir = lib.mkOption {
        type = lib.types.str;
        default = "/var/lib/hermes";
      };
    };
    config = lib.mkIf config.services.hermes-agent.enable {
      # Mirror upstream (nixosModules.nix): createUser creates the
      # service user/group and the stateDir tmpfiles entry, which the
      # real module also does. Without it the bot module's
      # tmpfiles rule for stateDir fails with "Unknown user".
      users.groups.${config.services.hermes-agent.group} = { };
      users.users.${config.services.hermes-agent.user} = {
        isSystemUser = true;
        group = config.services.hermes-agent.group;
        home = config.services.hermes-agent.stateDir;
        createHome = true;
        shell = pkgs.bashInteractive;
      };
      systemd.services.hermes-agent = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = "${pkgs.coreutils}/bin/true";
          Environment = lib.mapAttrsToList (n: v: "${n}=${v}") config.services.hermes-agent.environment ++ [
            "HERMES_PACKAGE_VERSION=${config.services.hermes-agent.package.version}"
          ];
        }
        // lib.optionalAttrs (config.services.hermes-agent.environmentFiles != [ ]) {
          EnvironmentFile = config.services.hermes-agent.environmentFiles;
        };
      };
    };
  };
  # Real package exposes callPackage-style `override { version; }` (see
  # nix/hermes-agent.nix). `mkHermesStub name groups` rebuilds the stub so
  # the selected package name and dependency groups are baked into its
  # launcher; `override` calls it with the new groups (postInstall is not
  # used because runCommand drops postInstall output).
  mkHermesStub =
    name: groups:
    pkgs.runCommand "hermes-agent-stub-0.0.0" { } ''
      mkdir -p $out/bin
      cat > $out/bin/hermes <<EOS
      #!/bin/sh
      # Introspection hook used by the bot test; the real hermes binary
      # has no such subcommand.
      if [ "$1" = "stub-info" ]; then
        echo ${lib.escapeShellArg "${name} groups=${builtins.concatStringsSep "," groups}"}
        exit 0
      fi
      exec ${pkgs.python3}/bin/python3 -u -c '
      import json, os, sys
      def send(obj):
          sys.stdout.write(json.dumps(obj) + "\n"); sys.stdout.flush()
      # Reproduce the real hermes startup touches before answering
      # initialize: get_container_exec_info() reads HERMES_HOME/
      # .container-mode unless HERMES_DEV=1 (and only swallows
      # FileNotFoundError), and plugin discovery lists HERMES_HOME/
      # plugins. In the oci-arm container the process could not traverse
      # the 2770 HERMES_HOME at all, so both failed with EACCES: the first killed
      # the child, the second silently dropped every plugin (including
      # mcp-serve itself). Touch both here like the real binary does, so
      # a permission regression fails the probe instead of passing.
      # The touches run on the first request, not at import time: the
      # parent forwarder spawns the child at startup, before the test has
      # created .container-mode/plugins, so an import-time listdir would
      # fail with FileNotFoundError on a healthy unit. The real binary
      # does its touches when the mcp-serve command runs (after the
      # gateway activation has created them), which is the first request
      # here. stderr is the only channel the parent forwarder leaves
      # alone (stdout is the JSON-RPC pipe), so report touches there.
      _home = os.environ.get("HERMES_HOME", "")
      print("stub hermes: HERMES_HOME=%r HERMES_DEV=%r euid=%s egid=%s groups=%s" % (_home, os.environ.get("HERMES_DEV"), os.geteuid(), os.getegid(), os.getgroups()), file=sys.stderr, flush=True)
      def _startup_touches():
          if _home and os.environ.get("HERMES_DEV") != "1":
              with open(os.path.join(_home, ".container-mode"), "r", encoding="utf-8-sig") as _f:
                  _f.read()
          if _home:
              os.listdir(os.path.join(_home, "plugins"))
      def call_tool(name, args):
          if name == "echo":
              text = "echo:" + str(args.get("text", ""))
          else:
              text = name + "-result"
          return {"content": [{"type": "text", "text": text}]}
      _touched = [False]
      while True:
          line = sys.stdin.readline()
          if not line:
              break
          try:
              req = json.loads(line)
          except Exception:
              continue
          if not _touched[0]:
              _touched[0] = True
              _startup_touches()
              # Mirror the real slow startup (~4s before the first answer)
              # so delivery timing matches oci-arm: the gateway must hold
              # the pending request stream until this answer arrives.
              import time as _time
              _time.sleep(4)
          method = req.get("method"); rid = req.get("id")
          # Echo the negotiated protocol version back like the real server:
          # clients pin their expectations (and any GET-stream resumption
          # behaviour) to it, so a fixed old version would test a path the
          # real clients never take.
          _proto = (req.get("params") or {}).get("protocolVersion") or "2024-11-05"
          if method == "initialize":
              send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": _proto, "capabilities": {"tools": {}}, "serverInfo": {"name": "hermes-stub", "version": "1.0"}}})
          elif method == "notifications/initialized":
              continue
          elif method == "tools/list":
              send({"jsonrpc": "2.0", "id": rid, "result": {"tools": [{"name": "echo", "description": "stub echo tool", "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}}}}]}})
          elif method == "tools/call":
              params = req.get("params", {})
              send({"jsonrpc": "2.0", "id": rid, "result": call_tool(params.get("name", ""), params.get("arguments", {}))})
          elif rid is not None:
              send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "method not found"}})
      '
      EOS
      chmod +x $out/bin/hermes
    '';
  stubPackage =
    name: groups:
    (mkHermesStub name groups).overrideAttrs (old: {
      passthru = (old.passthru or { }) // {
        override =
          args:
          (mkHermesStub name (args.extraDependencyGroups or [ ])).overrideAttrs (old2: {
            version = args.version or "0.0.0";
          });
      };
    });
  hermesStubMinimal = stubPackage "minimal" [ ];
  hermesStubFull = stubPackage "full" [ "all-extras" ];
  hermesStubInputs = {
    hermes-agent = {
      nixosModules.default = hermesStubModule;
      ref = "v1.0.2";
      packages.${system} = {
        default = hermesStubFull;
        minimal = hermesStubMinimal;
      };
    };
  };
  # mcp renders hermes mcp-serve only through the launcher script.
  # The locked nix-pkgs rev has no supergateway yet (it lives on the
  # local c5173e7 commit), so stand in a forwarder that parses the
  # same args and bridges Streamable HTTP to the stdio child, which
  # lets the test prove MCP round-trip, not just unit rendering.
  supergatewayStub = pkgs.writeShellScriptBin "supergateway" ''
    exec ${pkgs.python3}/bin/python3 -u -c '
    import json, subprocess, sys, threading
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    args = sys.argv[1:]
    def opt(name, default=None):
        try:
            return args[args.index(name) + 1]
        except Exception:
            return default
    stdio_cmd = opt("--stdio", "true").strip(chr(39))
    stateful = "--stateful" in args
    transport = opt("--outputTransport", "streamableHttp")
    port = int(opt("--port", "16617"))
    host = opt("--host", "localhost")
    path = opt("--streamableHttpPath", "/mcp")
    if transport != "streamableHttp":
        print("stub: unsupported transport " + str(transport), file=sys.stderr); sys.exit(2)
    # stderr inherits the service log (systemd journal), so the child
    # startup report and tracebacks stay visible alongside the
    # forwarder own messages instead of being discarded.
    print("stub supergateway: stateful=%s" % stateful, file=sys.stderr, flush=True)
    # In stub mode a single long-lived child serves every POST like the
    # real --stateful path. Without it the test would pass even if the
    # module dropped --stateful, because the old stateless forwarder
    # never respawned the child either.
    child = subprocess.Popen(stdio_cmd, shell=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=None, text=True, bufsize=1)
    lock = threading.Lock()
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format, *a):
            pass
        def do_POST(self):
            if self.path != path:
                self.send_response(404); self.end_headers(); return
            length = int(self.headers.get("Content-Length", "0") or "0")
            body = self.rfile.read(length).decode() if length else ""
            try:
                req = json.loads(body) if body.strip() else {}
            except Exception:
                req = {}
            with lock:
                child.stdin.write(json.dumps(req) + "\n"); child.stdin.flush()
                line = child.stdout.readline() if "id" in req else ""
            if "id" not in req:
                self.send_response(202); self.end_headers(); return
            try:
                payload = json.loads(line) if line.strip() else {}
            except Exception:
                payload = {}
            data = json.dumps(payload).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Mcp-Session-Id", "stub-session")
            self.end_headers()
            self.wfile.write(data)
        def do_GET(self):
            if self.path != path:
                self.send_response(404); self.end_headers(); return
            # Stateful exposes a standalone SSE stream on GET; stateless
            # answers 405. The probe asserts 200 + text/event-stream, so
            # dropping --stateful from the module fails the test here.
            if not stateful:
                self.send_response(405); self.end_headers(); return
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            try:
                self.wfile.write(b": keepalive\n\n"); self.wfile.flush()
            except Exception:
                pass
    server = ThreadingHTTPServer((host, port), Handler)
    print("stub listening on " + host + ":" + str(port) + path, file=sys.stderr, flush=True)
    try:
        server.serve_forever()
    finally:
        try:
            child.terminate()
        except Exception:
            pass
    ' "$@"
  '';
  # Streamable-HTTP MCP client: initialize, tools/list, tools/call.
  # Asserts inside the probe so a missing or empty response fails the
  # test directly instead of relying on grep over printed output.
  mcpProbe = pkgs.writeShellScriptBin "mcp-probe" ''
    ${pkgs.python3}/bin/python3 -c '
    import json, os, sys, urllib.request
    for k in list(os.environ):
        if k.lower().endswith("_proxy"):
            del os.environ[k]
    os.environ["no_proxy"] = "localhost"
    os.environ["NO_PROXY"] = "localhost"

    url = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:16617/mcp"
    session = [None]

    def post(payload):
        data = json.dumps(payload).encode()
        req = urllib.request.Request(url, data=data, headers={
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        })
        if session[0]:
            req.add_header("Mcp-Session-Id", session[0])
            # After initialize, real clients pin the negotiated version
            # on every request; the server may reject ones without it.
            req.add_header("MCP-Protocol-Version", "2025-11-25")
        with urllib.request.urlopen(req, timeout=30) as resp:
            sid = resp.headers.get("Mcp-Session-Id")
            if sid:
                session[0] = sid
            body = resp.read().decode()
        results = []
        for line in body.splitlines():
            line = line.strip()
            if line.startswith("data:"):
                results.append(json.loads(line[5:].strip()))
            elif line.startswith("{"):
                results.append(json.loads(line))
        return results

    def call(mid, method, params=None):
        payload = {"jsonrpc": "2.0", "id": mid, "method": method}
        if params is not None:
            payload["params"] = params
        return post(payload)

    def notify(method):
        post({"jsonrpc": "2.0", "method": method})

    def result_of(responses, mid):
        for r in responses:
            if r.get("id") == mid and "result" in r:
                return r["result"]
            if r.get("id") == mid and "error" in r:
                raise AssertionError("MCP error for id=%s: %s" % (mid, r.get("error")))
        raise AssertionError("no result for id=%s in %s" % (mid, responses))

    # id 0 like the real fallback-test client, whose requests race the
    # GET stream: the answer must arrive on the POST stream, not later.
    init = result_of(call(0, "initialize", {
        "protocolVersion": "2025-11-25",
        "capabilities": {},
        "clientInfo": {"name": "mcp-remote-fallback-test", "version": "0.0.0"},
    }), 0)
    assert init.get("serverInfo", {}).get("name") == "hermes-stub", init
    assert init.get("protocolVersion"), init
    assert init.get("protocolVersion") == "2025-11-25", init
    notify("notifications/initialized")

    # Open the standalone GET stream like the real client does right
    # after initialized: it must be accepted (not 405) and must not
    # disturb the POSTs racing it. Read briefly, then close.
    import threading, urllib.request as _u
    _get_result = {}
    def _open_get():
        try:
            _h = {"Accept": "text/event-stream"}
            if session[0]:
                _h["Mcp-Session-Id"] = session[0]
                _h["MCP-Protocol-Version"] = "2025-11-25"
            _req = _u.Request(url, headers=_h, method="GET")
            with _u.urlopen(_req, timeout=10) as _resp:
                _get_result["status"] = _resp.status
                _get_result["ctype"] = _resp.headers.get("Content-Type")
                _resp.read(0)
        except Exception as _e:
            _get_result["error"] = repr(_e)
    _t = threading.Thread(target=_open_get, daemon=True)
    _t.start()
    _t.join(8)
    assert _get_result.get("status") == 200, _get_result
    assert "text/event-stream" in str(_get_result.get("ctype", "")), _get_result

    listed = result_of(call(2, "tools/list"), 2)
    names = sorted(t["name"] for t in listed.get("tools", []))
    assert names == ["echo"], names

    called = result_of(call(3, "tools/call", {
        "name": "echo",
        "arguments": {"text": "hello"},
    }), 3)
    texts = [c.get("text", "") for c in called.get("content", [])]
    assert texts == ["echo:hello"], texts
    print("MCP_PROBE_OK", names, texts)
    '
  '';
  pkgsWithSupergateway = pkgs.extend (
    final: prev: {
      my = prev.my // {
        supergateway = supergatewayStub;
      };
    }
  );
in
pkgsWithSupergateway.testers.runNixOSTest {
  name = "ai-bot";

  node.specialArgs = {
    inherit lib;
    inputs = hermesStubInputs;
    hermesLockFile = builtins.toFile "hermes-lock.json" (
      builtins.toJSON {
        nodes."hermes-agent".original.ref = "v1.0.2";
      }
    );
  };

  nodes.machine = { config, ... }: {
    imports = [
      self.nixosModules.${system}.mySystemModules
      ../../../modules/ai/bot
    ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    environment.systemPackages = [ mcpProbe ] ++ [ config.services.hermes-agent.package ];
    my.system.ai.bot = {
      enable = true;
      settings.environment = {
        HERMES_ACCEPT_HOOKS = "1";
      };
      mcp = {
        enable = true;
        host = "localhost";
        port = 16617;
      };
    };
  };

  nodes.mcpOff = { ... }: {
    imports = [
      self.nixosModules.${system}.mySystemModules
      ../../../modules/ai/bot
    ];
    my.system.core.mutableSystem = true;
    my.system.ai.bot = {
      enable = true;
      # mcp stays off: hermes-mcp.service must not exist on this node.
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
    # bot derives the package version from the lock tag and overrides the package.
    machine.succeed("systemctl show hermes-agent -p Environment | grep -q 'HERMES_PACKAGE_VERSION=1.0.2'")
    # Default package selection: upstream packages.minimal (core only) with
    # exactly messaging/voice/edge-tts, not the `full` default.
    machine.succeed("hermes stub-info | grep -q '^minimal groups=messaging,voice,edge-tts$'")

    # mcp: supergateway launcher runs hermes mcp-serve on the configured endpoint.
    machine.wait_until_succeeds("systemctl list-unit-files hermes-mcp.service | grep -q hermes-mcp.service")
    machine.succeed("systemctl is-enabled hermes-mcp.service | grep -q enabled")
    machine.succeed("systemctl is-active --quiet hermes-mcp.service")
    # mcp-serve runs as the gateway user (see bot module): the old
    # side-user + SupplementaryGroups arrangement let the unit file
    # claim group membership the process never actually had inside the
    # nspawn container, so the child died on HERMES_HOME access.
    machine.succeed("systemctl show hermes-mcp -p User | grep -q 'User=hermes'")
    machine.succeed("systemctl show hermes-mcp -p Group | grep -q 'Group=hermes'")
    # HERMES_DEV=1 short-circuits the .container-mode read in
    # get_container_exec_info() before any file access.
    machine.succeed("systemctl show hermes-mcp -p Environment | grep -q 'HERMES_DEV=1'")
    machine.succeed("systemctl show hermes-mcp -p PrivateUsers | grep -q 'PrivateUsers=no'")
    machine.succeed("systemctl show hermes-mcp -p UMask | grep -q 'UMask=0007'")
    machine.succeed("systemctl show hermes-mcp -p Environment | grep -q 'HERMES_HOME=/var/lib/hermes/.hermes'")
    # supergateway args live in the launcher script, not the unit file.
    machine.succeed("grep -rq -- '--outputTransport streamableHttp' /nix/store/*hermes-mcp-supergateway/bin/hermes-mcp-supergateway")
    # --stateful keeps one session/child/GET stream instead of a fresh
    # slow child per POST (see bot module). Without it concurrent real
    # clients collide and slow starts miss the request stream.
    machine.succeed("grep -rq -- '--stateful' /nix/store/*hermes-mcp-supergateway/bin/hermes-mcp-supergateway")
    machine.succeed("grep -rq -- '--port 16617' /nix/store/*hermes-mcp-supergateway/bin/hermes-mcp-supergateway")
    machine.succeed("grep -rqF -- '--host localhost' /nix/store/*hermes-mcp-supergateway/bin/hermes-mcp-supergateway")
    machine.succeed("grep -rq -- '--streamableHttpPath /mcp' /nix/store/*hermes-mcp-supergateway/bin/hermes-mcp-supergateway")
    machine.succeed("grep -rq 'mcp-serve' /nix/store/*hermes-mcp-supergateway/bin/hermes-mcp-supergateway")
    machine.succeed("! grep -rq 'apiKey' /nix/store/*hermes-mcp-supergateway/bin/hermes-mcp-supergateway")
    machine.succeed("systemctl show hermes-mcp -p KillMode | grep -q 'KillMode=control-group'")
    machine.succeed("systemctl show hermes-mcp -p ProtectSystem | grep -q strict")

    # Fixture for the child hermes startup touches (see stub): the real
    # module's tmpfiles/activation create HERMES_HOME/plugins (2770)
    # and, only with container.enable, install .container-mode (0644,
    # upstream activation). The stub module stands in neither, so
    # create the files the way upstream would, owned by the gateway
    # user, then restart hermes-mcp so the child runs against them.
    # With HERMES_DEV=1 the .container-mode read is skipped entirely;
    # the plugins list must still succeed as user hermes.
    machine.succeed("install -d -m 2770 -o hermes -g hermes /var/lib/hermes/.hermes/plugins")
    machine.succeed("printf 'backend=docker\\n' | install -o hermes -g hermes -m 0644 /dev/stdin /var/lib/hermes/.hermes/.container-mode")
    machine.succeed("systemctl restart hermes-mcp.service")
    machine.wait_until_succeeds("systemctl is-active --quiet hermes-mcp.service")

    # MCP client round-trip against hermes-mcp: connect as an MCP
    # client (initialize, tools/list, tools/call) and assert a real
    # response comes back. This is the user-visible failure mode from
    # oci-arm (child hermes dies on HERMES_HOME access before answering),
    # which unit-state checks alone cannot catch.
    machine.wait_for_open_port(16617)
    machine.succeed("mcp-probe http://localhost:16617/mcp | grep -q MCP_PROBE_OK")

    mcpOff.start()
    mcpOff.fail("systemctl is-active --quiet hermes-mcp.service")
    mcpOff.succeed("! systemctl list-unit-files hermes-mcp.service | grep -q hermes-mcp.service")

    botOff.start()
    botOff.fail("systemctl is-active --quiet hermes-agent.service")
    botOff.succeed("systemctl show hermes-agent -p Environment | grep -q 'HERMES_ACCEPT_HOOKS' && exit 1 || exit 0")
  '';
}
