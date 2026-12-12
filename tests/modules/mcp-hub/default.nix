{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# The mcp hub module runs agentgateway as a systemd service on the
# configured port, installs the agentgateway binary on PATH and creates
# the agentgateway system user. Two fake stdio servers are registered
# in the global group through customServers, and an http probe client
# performs a real MCP round trip (initialize, tools/list, tools/call)
# against /groups/global/mcp, asserting the prefixed tool names and
# results. The second node proves the unit and binary stay absent
# while the hub is off.
let
  fakeMcpServer =
    name: tool: result:
    pkgs.writeShellScriptBin "fake-mcp-${name}" ''
      ${pkgs.python3}/bin/python3 -c '
      import sys, json
      def send(obj):
          sys.stdout.write(json.dumps(obj) + "\n"); sys.stdout.flush()
      def read():
          line = sys.stdin.readline()
          if not line: return None
          return json.loads(line)
      while True:
          req = read()
          if req is None: break
          m = req.get("method"); mid = req.get("id")
          if m == "initialize":
              send({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":"2024-11-05","capabilities":{"tools":{}},"serverInfo":{"name":"fake","version":"1.0"}}})
          elif m == "notifications/initialized":
              continue
          elif m == "tools/list":
              send({"jsonrpc":"2.0","id":mid,"result":{"tools":[{"name":"${tool}","description":"fake","inputSchema":{"type":"object","properties":{"text":{"type":"string"}}}}]}})
          elif m == "tools/call":
              args = req.get("params", {}).get("arguments", {})
              if "${tool}" == "echo_hello":
                  text = "echo:" + str(args.get("text", ""))
              else:
                  text = "${result}"
              send({"jsonrpc":"2.0","id":mid,"result":{"content":[{"type":"text","text":text}]}})
          elif mid is not None:
              send({"jsonrpc":"2.0","id":mid,"error":{"code":-32601,"message":"method not found"}})
      '
    '';

  fakeOne = fakeMcpServer "fakeone" "echo_hello" "";
  fakeTwo = fakeMcpServer "faketwo" "other_tool" "faketwo-result";

  mcpProbe = pkgs.writeShellScriptBin "mcp-probe" ''
    ${pkgs.python3}/bin/python3 -c '
    import json, urllib.request, os
    for k in list(os.environ):
        if k.lower().endswith("_proxy"):
            del os.environ[k]
    os.environ["no_proxy"] = "localhost"
    os.environ["NO_PROXY"] = "localhost"

    base = "http://localhost:15101/groups/global/mcp"
    session = [None]

    def post(payload):
        data = json.dumps(payload).encode()
        req = urllib.request.Request(base, data=data, headers={
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        })
        if session[0]:
            req.add_header("Mcp-Session-Id", session[0])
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

    init = call(1, "initialize", {
        "protocolVersion": "2024-11-05",
        "capabilities": {},
        "clientInfo": {"name": "probe", "version": "1.0"},
    })
    assert init, "empty initialize response"
    notify("notifications/initialized")

    listed = call(2, "tools/list")
    names = [t["name"] for r in listed for t in r.get("result", {}).get("tools", [])]
    assert "fakeone_echo_hello" in names, names
    assert "faketwo_other_tool" in names, names

    called = call(3, "tools/call", {
        "name": "fakeone_echo_hello",
        "arguments": {"text": "hello"},
    })
    texts = [c.get("text", "") for r in called for c in r.get("result", {}).get("content", [])]
    assert "echo:hello" in texts, texts

    called2 = call(4, "tools/call", {
        "name": "faketwo_other_tool",
        "arguments": {},
    })
    texts2 = [c.get("text", "") for r in called2 for c in r.get("result", {}).get("content", [])]
    assert "faketwo-result" in texts2, texts2
    print("MCP_PROBE_OK", names)
    '
  '';
in
pkgs.testers.runNixOSTest {
  name = "mcp-hub";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.mcp = {
      enable = true;
      hub = {
        enable = true;
        host = "localhost";
        port = 15101;
      };
      servers.global.customServers = {
        fakeone.configFile = pkgs.writeText "fakeone.json" (
          builtins.toJSON {
            command = lib.getExe fakeOne;
            args = [ ];
          }
        );
        faketwo.configFile = pkgs.writeText "faketwo.json" (
          builtins.toJSON {
            command = lib.getExe fakeTwo;
            args = [ ];
          }
        );
      };
    };
    environment.systemPackages = [ mcpProbe ];
  };

  nodes.hubOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    machine.wait_for_unit("agentgateway.service")
    machine.wait_for_open_port(15101)
    machine.succeed("systemctl is-enabled agentgateway.service | grep -q enabled")
    machine.succeed("which agentgateway")
    machine.succeed("id agentgateway")
    machine.succeed("mcp-probe")

    hubOff.start()
    hubOff.fail("systemctl is-active --quiet agentgateway.service")
    hubOff.succeed("! systemctl list-unit-files agentgateway.service | grep -q agentgateway.service")
    hubOff.fail("which agentgateway")
  '';
}
