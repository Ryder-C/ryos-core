# Caddy serves both listeners at media.ryder.rs.
{
  nixos = {
    config,
    lib,
    pkgs,
    ...
  }: let
    state = "/var/lib/nixflix/silo";
  in {
    ryos.silo = true;
    hardware.nvidia-container-toolkit.enable = true;

    virtualisation.oci-containers.containers.silo = {
      # Upstream all-in-one image (linux/amd64), including PostgreSQL and Redis.
      image = "ghcr.io/silo-server/silo-server@sha256:ae8a6b1692e895ae31ba2dbfdda909d9e0ee24fc35f1ba1d5903aa87b976f937";
      ports = ["127.0.0.1:8090:8080" "127.0.0.1:8097:8096"];
      volumes = [
        "/storage/media/library:/mnt/media:ro"
        "${state}/config:/config"
        "${state}/transcode:/tmp/silo-transcode"
        "${state}/download-artifacts:/tmp/silo-download-artifacts"
      ];
      environment = {
        SILO_PUBLIC_URL = "https://media.ryder.rs";
        SILO_JELLYFIN_ENABLED = "true";
        SILO_JELLYFIN_PUBLIC_URL = "https://media.ryder.rs";
        ENABLE_REDIS = "true";
        PGID = "169"; # media on fornax, as in OnePacerr
        TZ = "America/Los_Angeles";
      };
      environmentFiles = ["${state}/silo.env"];
      extraOptions = ["--device=nvidia.com/gpu=all" "--stop-timeout=120"];
    };

    systemd.services."${config.virtualisation.oci-containers.backend}-silo" = {
      unitConfig.RequiresMountsFor = "/storage";
      serviceConfig.TimeoutStopSec = lib.mkForce 150;
      preStart = ''
        umask 077
        mkdir -p ${state}/{config,transcode,download-artifacts}
        # Keep the encryption key across rebuilds and out of the Nix store.
        if [ ! -e ${state}/silo.env ]; then
          key=$(${pkgs.openssl}/bin/openssl rand -base64 48)
          echo "SECRET_KEY=$key" > ${state}/silo.env.tmp
          mv ${state}/silo.env.tmp ${state}/silo.env
        fi
      '';
    };
  };
}
