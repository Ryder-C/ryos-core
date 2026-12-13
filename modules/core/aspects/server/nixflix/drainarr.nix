# Use Silo history when present, otherwise Janitorr's Jellyfin history.
{inputs, ...}: {
  flake-file.inputs.drainarr = {
    url = "github:ryder-c/drainarr";
    inputs.nixpkgs.follows = "nixpkgs";
  };

  ry.nixflix.provides.drainarr = {
    nixos = {
      config,
      lib,
      host,
      pkgs,
      secretValue,
      ...
    }: let
      hasSilo = config.ryos.silo;
      hasKey = host.secrets ? silo-api-path;
      janitorrStatsPort = 8083;

      janitorrStatsApplicationYml = pkgs.writeText "janitorr-stats-application.yml" ''
        jellyfin:
          base-url: "http://localhost:8096"
          api-key: "${secretValue "jellyfin-api"}"
          poll-interval: "60s"

        quarkus:
          http:
            port: ${toString janitorrStatsPort}
          datasource:
            db-kind: sqlite
            jdbc:
              url: "jdbc:sqlite:/data/janitorr-stats.db"
          log:
            category:
              "com.github.schaka":
                level: INFO
      '';
    in {
      imports = [inputs.drainarr.nixosModules.default];

      warnings =
        lib.optional (hasSilo && !hasKey)
        "Drainarr needs a Silo API key. Set facts.secrets.silo-api-path to its runtime path.";

      services.drainarr = {
        enable = !hasSilo || hasKey;
        settings = {
          dry_run = false;
          disk_path = "/storage";
          target_usage = "90%";
          check_interval = "30m";
          min_added_age = "12d";

          stats =
            if hasSilo
            then {
              kind = "silo";
              url = "http://127.0.0.1:8090/";
              api_key = "@SILO_API_KEY@";
            }
            else {
              kind = "janitorr";
              url = "http://localhost:${toString janitorrStatsPort}";
            };

          radarr = [
            {
              label = "movies";
              url = "http://localhost:7878";
              api_key = secretValue "radarr-api";
            }
          ];
          sonarr = [
            {
              label = "shows";
              url = "http://localhost:8989";
              api_key = secretValue "sonarr-api";
            }
            {
              label = "anime";
              url = "http://localhost:8990";
              api_key = secretValue "sonarr-anime-api";
            }
          ];
        };
      };

      # Only the placeholder enters the store. The module installs config.toml
      # read-only before we substitute the credential in its runtime copy.
      systemd.services.drainarr = lib.mkIf (hasSilo && hasKey) {
        unitConfig.RequiresMountsFor = "/storage";
        serviceConfig = {
          LoadCredential = "silo-api:${host.secrets.silo-api-path}";
          ExecStartPre = lib.mkAfter [
            "+${lib.getExe pkgs.replace-secret} @SILO_API_KEY@ %d/silo-api /run/drainarr/config.toml"
          ];
        };
      };

      users = lib.mkIf (!hasSilo) {
        groups.janitorr-stats = {};
        users.janitorr-stats = {
          isSystemUser = true;
          group = "janitorr-stats";
          description = "Janitorr-stats service user";
          home = "/var/lib/janitorr-stats";
        };
      };

      systemd.tmpfiles.rules = lib.mkIf (!hasSilo) [
        "d /var/lib/janitorr-stats 0750 janitorr-stats janitorr-stats -"
        "d /var/lib/janitorr-stats/data 0750 janitorr-stats janitorr-stats -"
      ];

      virtualisation.oci-containers.containers.janitorr-stats = lib.mkIf (!hasSilo) {
        image = "ghcr.io/schaka/janitorr-stats:stable-sqlite";
        volumes = [
          "${janitorrStatsApplicationYml}:/work/config/application.yml:ro"
          "/var/lib/janitorr-stats/data:/data"
        ];
        environment.TZ = "America/Los_Angeles";
        extraOptions = [
          "--user=${toString config.users.users.janitorr-stats.uid}:${toString config.users.groups.janitorr-stats.gid}"
          "--network=host"
        ];
      };
    };
  };
}
