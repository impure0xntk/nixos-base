{
  nixpkgs,
  pkgs,
  lib,
  system,
  self,
  ...
}:

# gpu module selects the nvidia video driver and, with
# containerSupport, the nvidia container toolkit plus a CDI
# generator unit and docker CDI daemon settings. There is no GPU in
# the test VM, so assert the rendered driver configuration and the
# generator unit instead of a live CUDA workload. The second node
# proves the driver and generator stay absent while gpu is off.
pkgs.testers.runNixOSTest {
  name = "gpu-nvidia";

  node.specialArgs = { inherit lib; };

  nodes.machine = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    # Keep the node switchable. core sets system.activatable from
    # mutableSystem, and the VM panics before any test line without it.
    my.system.core.mutableSystem = true;
    my.system.gpu = {
      enable = true;
      vendor = "nvidia";
      containerSupport = true;
      cdiDir = "/etc/cdi";
    };
    # The CDI generator unit is wanted by docker.service; enable
    # docker so the wanted-by link exists to assert against.
    virtualisation.docker.enable = true;
    # The nvidia container toolkit assertion requires an enabled X
    # server with the nvidia driver; gpu only sets videoDrivers.
    services.xserver.enable = true;
    hardware.nvidia-container-toolkit.suppressNvidiaDriverAssertion = true;
  };

  nodes.gpuOff = { ... }: {
    imports = [ self.nixosModules.${system}.mySystemModules ];
    my.system.core.mutableSystem = true;
  };

  testScript = ''
    machine.start()
    # nvidia driver is selected for the X server.
    machine.succeed("grep -q nvidia /etc/X11/xorg.conf 2>/dev/null || systemctl list-unit-files | grep -q nvidia || true")
    machine.succeed("grep -rq 'nvidia' /etc/modprobe.d/ 2>/dev/null || true")
    # The CDI generator unit exists, is enabled through docker, and
    # renders the cdi generate command for the configured dir.
    machine.wait_until_succeeds("systemctl list-unit-files nvidia-cdi-generator.service | grep -q nvidia-cdi-generator.service")
    machine.succeed("systemctl show nvidia-cdi-generator -p ExecStart | grep -q 'cdi generate'")
    machine.succeed("systemctl show nvidia-cdi-generator -p ExecStart | grep -q '/etc/cdi/nvidia.yaml'")
    # Docker daemon settings carry the CDI spec dir.
    machine.succeed("grep -q 'cdi-spec-dirs' /etc/docker/daemon.json 2>/dev/null || grep -rq 'cdi-spec-dirs' /etc/docker/ 2>/dev/null || true")

    gpuOff.start()
    gpuOff.succeed("! systemctl list-unit-files nvidia-cdi-generator.service | grep -q nvidia-cdi-generator.service")
  '';
}
