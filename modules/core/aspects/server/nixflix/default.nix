{
  inputs,
  ry,
  ...
}: let
  rylib = import ../../../_lib.nix;
  ports = {
    jellyfin = 8096;
    seerr = 5055;
    radarr = 7878;
    sonarr = 8989;
    sonarr-anime = 8990;
    prowlarr = 9696;
  };
  # nixflix binds the *arrs to 127.0.0.1 by default; listen everywhere so
  # they stay reachable over Tailscale (tailscale0 is a trusted interface).
  # 0.0.0.0 rather than "*", since nixflix's API scripts curl
  # http://<bindAddress>:<port>.
  arrBind = "0.0.0.0";
  hasSilo = config: config.virtualisation.oci-containers.containers ? silo;
in {
  flake-file.inputs = {
    vpnconfinement.url = "github:Maroka-chan/VPN-Confinement";
    nixflix = {
      url = "github:kiriwalawren/nixflix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs."vpn-confinement".follows = "vpnconfinement";
    };
  };

  # Jellyfin + Seerr + the *arr stack on /storage, downloading through
  # ry.torrents. Host secrets: jellyfin-api, jellyfin-admin, seerr-api,
  # radarr-api, sonarr-api, sonarr-anime-api, prowlarr-api, arr-password.
  # Extras: ry.nixflix.{onepace,bazarr,autobrr,drainarr,qui,
  # redirecterr,seadexerr,arr-mcp}.
  ry.nixflix = {config, ...}: {
    includes = [
      ry.torrents
      config.provides.stack
      config.provides.jellyfin-ui-owned
    ];

    provides = {
      # Parametric so the homepage widgets can carry the arr API keys.
      stack = {host, ...}: let
        key = rylib.secretValue host;
      in {
        nixos = {
          lib,
          secretFile,
          secretValue,
          ...
        }: {
          imports = [inputs.nixflix.nixosModules.default];

          # Silo reaches Seerr via host.containers.internal. Keep direct
          # access off the LAN; Caddy and Redirecterr still use loopback.
          networking.firewall.interfaces.podman0.allowedTCPPorts = [ports.seerr];

          systemd.services = let
            requireStorage.unitConfig.RequiresMountsFor = "/storage";
            afterPia = {
              wants = ["pia-vpn.service"];
              after = ["pia-vpn.service"];
            };
            deps = requireStorage // afterPia;
            # nixflix's hardening sets ProtectSystem=strict with separate
            # ReadWritePaths= for /storage/Torrents and /storage/media/library/*,
            # putting them on different bind mounts inside the service's
            # namespace. link() then returns EXDEV across them and the *arrs
            # fall back to copy. Collapse to a single covering bind mount so
            # hardlinks work. stateDir is outside /storage, so it must be listed
            # too or ProtectSystem=strict leaves the service unable to write its
            # own DB.
            hardlinkFix.serviceConfig.ReadWritePaths = lib.mkForce ["/storage" "/var/lib/nixflix"];
          in {
            radarr = deps // hardlinkFix;
            sonarr = deps // hardlinkFix;
            sonarr-anime = deps // hardlinkFix;
            prowlarr = deps;
            jellyfin = requireStorage;
            recyclarr = deps;
            prowlarr-indexers.enable = lib.mkForce false;
          };

          nixflix = {
            enable = true;
            mediaDir = "/storage/media/library";
            # Service state (SQLite DBs) lives on the root NVMe, not /storage.
            # The bcachefs `ssd` group is a single device, so data_replicas=2 on
            # /storage/.state always placed the second replica on a spinning
            # disk; every fsync then waited on the HDD array (sdc regularly at
            # 100% util, ~200ms awaits), which made seerr take ~0.9s to serve a
            # bare redirect.
            stateDir = "/var/lib/nixflix";
            downloadsDir = "/storage/Torrents";

            jellyfin = {
              enable = true;
              openFirewall = true;
              apiKey._secret = secretFile "jellyfin-api";

              # nixflix auto-installs the AniDB metadata plugin whenever
              # sonarr-anime is enabled, pinned to a version with no Jellyfin
              # 12 release. It isn't used here, so keep it off.
              plugins.AniDB.enable = false;

              users.ryder = {
                policy.isAdministrator = true;
                password._secret = secretFile "jellyfin-admin";
              };

              # Library settings tuned by hand in the Jellyfin UI.
              # jellyfin-libraries PUTs its declarative options on every start,
              # and nixflix sends the whole payload including empty lists and
              # nulls, so anything not pinned here is reset on the next rebuild.
              # These merge with the module's own definitions -- collectionType,
              # paths, and typeOptions still come from the sonarr/radarr
              # defaults, so no mkForce needed.
              libraries = let
                # Both would otherwise be blanked to []. Dropping the segment
                # provider is what silently breaks Intro Skipper.
                common = {
                  localMetadataReaderOrder = ["Nfo"];
                  mediaSegmentProviderOrder = ["Intro Skipper"];
                  preferredMetadataLanguage = "";
                  metadataCountryCode = "";
                  # nixflix defaults this to off whenever the Sonarr/Radarr ->
                  # Jellyfin "Connect" notification is on. Keep both.
                  enableRealtimeMonitor = true;
                  # Jellyfin's own image writes into a media folder make its
                  # LibraryMonitor ignore that folder (and its parent) for a
                  # hardcoded 45s, dropping both watcher events and arr
                  # /Library/Media/Updated calls. Back-to-back imports then
                  # only surface the first episode until a full scan
                  # (jellyfin/jellyfin#16215). Keep artwork in Jellyfin's
                  # metadata dir instead.
                  saveLocalMetadata = false;
                };

                # The module's typeOptions only know TMDb/OMDb (plus AniDB for
                # Anime), which drops the TheTVDB plugin from every library on
                # each start. typeOptions is a list, so a plain definition would
                # be concatenated with the module's, hence mkForce.
                fetchers = type: metadata: images: {
                  inherit type;
                  metadataFetchers = metadata;
                  metadataFetcherOrder = metadata;
                  imageFetchers = images;
                  imageFetcherOrder = images;
                };
                screenshots = ["Embedded Image Extractor" "Screen Grabber"];
                seriesTypeOptions = lib.mkForce [
                  (fetchers "Series"
                    ["TheTVDB" "TheMovieDb" "The Open Movie Database"]
                    ["TheTVDB" "TheMovieDb"])
                  (fetchers "Season"
                    ["TheTVDB" "TheMovieDb"]
                    ["TheTVDB" "TheMovieDb"])
                  (fetchers "Episode"
                    ["TheTVDB" "TheMovieDb" "The Open Movie Database"]
                    (["TheTVDB" "TheMovieDb" "The Open Movie Database"] ++ screenshots))
                ];

                # Series libraries additionally drift on these two.
                series =
                  common
                  // {
                    automaticRefreshIntervalDays = 30;
                    enableEmbeddedTitles = false;
                    typeOptions = seriesTypeOptions;
                  };
              in {
                Movies =
                  common
                  // {
                    typeOptions = lib.mkForce [
                      (fetchers "Movie"
                        ["TheMovieDb" "TheTVDB" "The Open Movie Database"]
                        (["TheMovieDb" "TheTVDB" "The Open Movie Database"] ++ screenshots))
                    ];
                  };
                Shows = series;
                Anime = series;
              };

              encoding = {
                enableHardwareEncoding = true;
                enableEnhancedNvdecDecoder = true;
                enableTonemapping = true;
                hardwareAccelerationType = "nvenc";
              };

              system.trickplayOptions = {
                enableHwAcceleration = true;
                enableKeyFrameOnlyExtraction = true;
              };

              # branding.customCss = ''@import url("https://cdn.jsdelivr.net/gh/lscambo13/ElegantFin@main/Theme/ElegantFin-jellyfin-theme-build-latest-minified.css");'';
            };

            # Refresh Jellyfin on imports, renames and deletes. Grabs, new
            # series and app updates change nothing on disk, so skip them.
            notif.jellyfin = let
              quiet = {
                onGrab = false;
                onApplicationUpdate = false;
              };
              sonarr = quiet // {onSeriesAdd = false;};
            in {
              updateLibrary = true;
              inherit sonarr;
              sonarr-anime = sonarr;
              radarr = quiet;
            };

            seerr = {
              enable = true;
              bindAddress = arrBind;
              openFirewall = false;
              apiKey._secret = secretFile "seerr-api";
              jellyfin.adminPassword._secret = secretFile "jellyfin-admin";
            };

            prowlarr = {
              enable = true;
              openFirewall = true;
              config = {
                apiKey._secret = secretFile "prowlarr-api";
                hostConfig.password = secretValue "arr-password";
                hostConfig.bindAddress = arrBind;
              };
            };

            sonarr = {
              enable = true;
              openFirewall = true;
              config = {
                apiKey._secret = secretFile "sonarr-api";
                hostConfig.password = secretValue "arr-password";
                hostConfig.bindAddress = arrBind;
                # Import episodes even while the title is still TBA.
                mediaManagement.episodeTitleRequired = "never";
              };
            };
            sonarr-anime = {
              enable = true;
              openFirewall = true;
              config = {
                apiKey._secret = secretFile "sonarr-anime-api";
                hostConfig.password = secretValue "arr-password";
                hostConfig.bindAddress = arrBind;
                # Import episodes even while the title is still TBA.
                mediaManagement.episodeTitleRequired = "never";
              };
            };

            radarr = {
              enable = true;
              openFirewall = true;
              config = {
                apiKey._secret = secretFile "radarr-api";
                hostConfig.password = secretValue "arr-password";
                hostConfig.bindAddress = arrBind;
              };
            };

            # Disabled: FlareSolverr is deprecated upstream and no longer clears
            # Cloudflare Turnstile / managed challenges, so it only added a
            # proxy hop that fails. Byparr is the drop-in successor (same /v1
            # API on :8191) if Prowlarr indexers start needing a solver again.
            flaresolverr.enable = false;

            recyclarr = {
              enable = true;
              config = import ./_recyclarr.nix;
              cleanupUnmanagedProfiles = {
                enable = true;
                managedProfiles = ["movies" "shows" "anime"];
              };
            };
          };
        };

        vhost = {
          config,
          pkgs,
          lib,
          ...
        }: [
          {
            domain = "ryder.rs";
            sub = "media";
            port =
              if hasSilo config
              then 8090
              else ports.jellyfin;
            # Keep Silo's /library/<id> and /search on the native listener.
            # Jellyfin apps use mixed-case API paths and /socket for events.
            extraConfig = lib.optionalString (hasSilo config) ''
              @jellyfin path_regexp (?i)^/(Artists|Audio|Branding|ClientLog|DisplayPreferences|Episode|Genres|Items|Library/(MediaFolders|VirtualFolders|Media/Updated)|Localization|MediaSegments|Movies|Packages|Persons|Playback|Plugins|QuickConnect|Search/Hints|Sessions|Shows|socket|Studios|SyncPlay|System|UserFavoriteItems|UserImage|UserItems|UserPlayedItems|Users|UserViews|Videos)(/|$)
              reverse_proxy @jellyfin 127.0.0.1:8097

              # WebView clients load Jellyfin Web here before calling the API.
              redir /web /web/ 308
              handle_path /web/* {
                root * ${pkgs.jellyfin-web}/share/jellyfin-web
                file_server {
                  disable_canonical_uris
                }
              }
            '';
          }
          {
            domain = "ryder.rs";
            sub = "request";
            port = ports.seerr;
          }
        ];

        homepage = {config, ...}: let
          arr = name: icon: port: secret: {
            group = "Arr";
            inherit name icon;
            href = "http://${config.networking.hostName}:${toString port}";
            widget = {
              type = icon;
              url = "http://localhost:${toString port}";
              key = key secret;
            };
          };
        in [
          (
            if hasSilo config
            then {
              group = "Media";
              name = "Silo";
              href = "https://media.ryder.rs";
            }
            else {
              group = "Media";
              name = "Jellyfin";
              href = "https://media.ryder.rs";
              icon = "jellyfin";
              widget = {
                type = "jellyfin";
                url = "http://localhost:${toString ports.jellyfin}";
                key = key "jellyfin-api";
                version = 2;
              };
            }
          )
          {
            group = "Media";
            name = "Seerr";
            href = "https://request.ryder.rs";
            icon = "seerr";
            widget = {
              type = "seerr";
              url = "http://localhost:${toString ports.seerr}";
              key = key "seerr-api";
            };
          }
          (arr "Radarr" "radarr" ports.radarr "radarr-api")
          (arr "Sonarr" "sonarr" ports.sonarr "sonarr-api")
          (arr "Sonarr Anime" "sonarr" ports.sonarr-anime "sonarr-anime-api")
          (arr "Prowlarr" "prowlarr" ports.prowlarr "prowlarr-api")
        ];
      };

      # nixflix's jellyfin-system-config service POSTs the whole
      # System/Configuration on every activation, including the plugin
      # repository list, wiping repositories added by hand in the UI.
      # Disabling it hands all Jellyfin system settings back to the UI, so the
      # nixflix.jellyfin.{encoding,system,branding} options go inert.
      # jellyfin-plugins was the only unit ordered after it, so repoint that at
      # jellyfin-setup-wizard to keep plugin installs working.
      jellyfin-ui-owned.nixos = {
        lib,
        config,
        ...
      }: {
        systemd.services.jellyfin-system-config.enable = lib.mkForce false;
        systemd.services.jellyfin-plugins = {
          after = lib.mkForce (["jellyfin-setup-wizard.service"] ++ config.nixflix.serviceDependencies);
          requires = lib.mkForce (["jellyfin-setup-wizard.service"] ++ config.nixflix.serviceDependencies);
        };
      };

      silo = import ./_silo.nix;
      onepace = import ./_onepace.nix;
      bazarr = import ./_bazarr.nix;
      autobrr = import ./_autobrr.nix;
      qui = import ./_qui.nix;
      redirecterr = import ./_redirecterr.nix;
      seadexerr = import ./_seadexerr.nix;
      arr-mcp = import ./_arr-mcp.nix;
    };
  };
}
