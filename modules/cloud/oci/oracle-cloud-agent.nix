# Oracle Cloud Agent (OCA) packaged from Oracle's official snap.
#
# Oracle distributes OCA as an RPM for Oracle Linux and as a snap for other
# distros (Ubuntu, Debian, Fedora, openSUSE, Arch). nixpkgs has no
# oracle-cloud-agent package, so this derivation unpacks the official snap — a
# plain squashfs of statically linked Go binaries — and runs it without
# snapd. It is what void-oci does for Void Linux on OCI, adapted for NixOS.
#
# Bump the pin:
#   curl -H 'Snap-Device-Series: 16' \
#     https://api.snapcraft.io/v2/snaps/info/oracle-cloud-agent
#   -> channel-map[].download.url  (.revision, .version, sha3-384)
#   download each arch's .snap and `sha256sum` it; update rev + sha256 below.
#
# Snap layout (verified against revisions 119/120 of snap id
# ltx4XjES2e2ujitNIuO5GxPYDM6lp6ry):
#   agent                         main daemon
#   plugins/<name>/<name>         plugin binary (dir layout)
#   plugins/bastions              plugin binary shipped as a *file*, not a dir
#   plugins/<name>/config/config.yml   plugin configuration
#   plugins/bastions-config/config.yml (bastions plugin config)
#
# Note: the agent applies file capabilities (CAP_DAC_OVERRIDE) to the
# bastions plugin itself at startup. That needs a writable path, which the
# Nix store is not, so the NixOS module mirrors plugins into /var/lib first
# (see ./default.nix).

{
  lib,
  stdenv,
  fetchurl,
  squashfsTools,
}:

let
  snap =
    ({
      x86_64-linux = {
        rev = "119";
        sha256 = "d08d39a2c38cb16108cc143a3f2e99761ff783d303a34e01aa2ba3a38f39a71d";
      };
      aarch64-linux = {
        rev = "120";
        sha256 = "33ffa309feac27889d44878b7d2d9fd83ec22de20d779864996be478bab0036c";
      };
    }).${stdenv.hostPlatform.system}
      or (throw "oracle-cloud-agent: unsupported system ${stdenv.hostPlatform.system}");

  snapId = "ltx4XjES2e2ujitNIuO5GxPYDM6lp6ry";

  # Plugins this package knows how to normalise. The NixOS module decides
  # which of them to activate; defaults are gomon + bastions only.
  knownPlugins = [
    "gomon"
    "unifiedmonitoring"
    "oci-blockautoconfig"
    "oci-vulnerabilityscan"
    "oci-wlp"
    "oci-osmh"
    "bastions"
  ];
in
stdenv.mkDerivation {
  pname = "oracle-cloud-agent";
  version = "1.59.0-12";

  src = fetchurl {
    url = "https://api.snapcraft.io/api/v1/snaps/download/${snapId}_${snap.rev}.snap";
    inherit (snap) sha256;
  };

  nativeBuildInputs = [ squashfsTools ];

  dontConfigure = true;
  dontUnpack = true;
  dontFixup = true; # Go binaries are static; nothing to patch.

  buildPhase = ''
    runHook preBuild
    unsquashfs -d snap "$src"
    test -x snap/agent || { echo "unexpected snap layout: missing snap/agent" >&2; exit 1; }
    runHook postBuild
  '';

  installPhase = ''
        runHook preInstall
        mkdir -p \
          $out/lib/oracle-cloud-agent/plugins \
          $out/share/oracle-cloud-agent/plugins \
          $out/bin

        install -Dm755 snap/agent $out/lib/oracle-cloud-agent/agent

        # Normalise plugin binaries to plugins/<name>/<name>, because agent.yml
        # (and Oracle Linux's RPM) expect that layout. plugins/bastions is
        # shipped as a file directly under plugins/ in the snap.
        for p in ${lib.escapeShellArgs knownPlugins}; do
          if [ -f "snap/plugins/$p" ]; then
            install -Dm755 "snap/plugins/$p" "$out/lib/oracle-cloud-agent/plugins/$p/$p"
          elif [ -x "snap/plugins/$p/$p" ]; then
            install -Dm755 "snap/plugins/$p/$p" "$out/lib/oracle-cloud-agent/plugins/$p/$p"
          fi
        done

        # Plugin configs live under <plugin>/config/config.yml, or in a sibling
        # <plugin>-config/config.yml directory (bastions).
        for p in ${lib.escapeShellArgs knownPlugins}; do
          for c in "snap/plugins/$p/config/config.yml" "snap/plugins/$p-config/config.yml"; do
            if [ -f "$c" ]; then
              install -Dm444 "$c" "$out/share/oracle-cloud-agent/plugins/$p/config.yml"
            fi
          done
          # Always leave a stub so the module can point environment.etc at a
          # path that exists even when the snap ships no config for a plugin.
          [ -f "$out/share/oracle-cloud-agent/plugins/$p/config.yml" ] \
            || echo '{}' > "$out/share/oracle-cloud-agent/plugins/$p/config.yml"
        done

        cat > $out/bin/oracle-cloud-agent <<EOF
    #!${stdenv.shell}
    exec "$out/lib/oracle-cloud-agent/agent" "\$@"
    EOF
        chmod +x $out/bin/oracle-cloud-agent

        runHook postInstall
  '';

  meta = with lib; {
    description = "Oracle Cloud Agent: OCI compute instance management daemon (official snap, repackaged without snapd)";
    platforms = platforms.linux;
  };
}
