# Post-Quantum (PQC) and next-generation cryptography for the SSH transport.
# https://dev.to/roland_abouyounes_0ba25d/a-free-checklist-and-playbooks-for-the-post-quantum-move-3p12
#
# Scope: SSH only. Other crypto avenues (TLS, WireGuard, LUKS, age/sops) are
# governed elsewhere and intentionally not touched here.
#
# Threat model: "harvest now, decrypt later". An attacker records ciphertext
# today and breaks the key exchange once a cryptographically relevant quantum
# computer exists. Hybrid KEX keeps the classical exchange inside the result,
# so a break of either component alone yields no key.
#
# Pure PQ algorithms are deliberately absent: OpenSSH signs the KEX transcript
# with a classical host key, so a PQ KEX alone still leaves an authentication
# avenue open. Hybrid is the only deployable step today.
#
# Reference: https://www.openssh.com/pq.html
{ config, lib, ... }:
let
  # opensshVersionAtLeast "9.9" is true for 9.9, 10.6p2, and beyond.
  opensshVersionAtLeast =
    required:
    let
      # "10.6p2" -> 10.6; the port suffix is not part of the version.
      actual = lib.concatStringsSep "."
        (lib.take 2 (lib.splitVersion config.programs.ssh.package.version));
    in
    lib.versionAtLeast actual required;

  # mlkem768x25519-sha256: FIPS 203 ML-KEM-768 + X25519, OpenSSH 9.9+.
  hasMlKem = opensshVersionAtLeast "9.9";
  # sntrup761x25519-sha512: NTRU Prime + X25519, OpenSSH 8.5+ default.
  # Kept as fallback for 9.x peers that predate ML-KEM.
  hasSntrup = opensshVersionAtLeast "8.5";
  # Classical fallback, only for peers predating OpenSSH 8.5.
  needsClassicalFallback = !(hasMlKem || hasSntrup);
in
{
  config = {
    assertions = [
      {
        assertion = (hasMlKem || hasSntrup);
        message = "my.system needs OpenSSH "
          + "8.5 or newer for a post-quantum hybrid key exchange, got "
          + "${config.programs.ssh.package.version}.";
      }
    ];

    services.openssh.settings = {
      # NixOS enableRecommendedAlgorithms already leads with mlkem768x25519-sha256
      # but keeps classical algorithms in the list; pinning makes it explicit and
      # survives enableRecommendedAlgorithms = false.
      KexAlgorithms = (
        lib.optionals hasMlKem [ "mlkem768x25519-sha256" ]
        ++ lib.optionals hasSntrup [
          "sntrup761x25519-sha512"
          "sntrup761x25519-sha512@openssh.com"
        ]
        ++ lib.optionals needsClassicalFallback [
          "curve25519-sha256"
          "curve25519-sha256@libssh.org"
        ]
      );

      # AEAD only. CTR modes are unauthenticated and STIG V-268089 predates
      # chacha20-poly1305 and GCM, so this supersedes that requirement.
      Ciphers = [
        "chacha20-poly1305@openssh.com"
        "aes256-gcm@openssh.com"
        "aes128-gcm@openssh.com"
      ];

      # Encrypt-then-MAC with SHA-2 only. Truncated ETM tags weaken the
      # integrity check without a throughput gain worth having.
      Macs = [
        "hmac-sha2-512-etm@openssh.com"
        "hmac-sha2-256-etm@openssh.com"
      ];
    };
  };
}

