{
  inputs,
  ry,
  ...
}: {
  flake-file.inputs = {
    # Coding agents (claude-code, codex, opencode, pi) and the ChatGPT desktop
    # app, updated daily. Not following nixpkgs: it is only tested against its
    # own pin, and that is what cache.numtide.com has prebuilt.
    llm-agents.url = "github:numtide/llm-agents.nix";
    humanizer = {
      url = "github:blader/humanizer";
      flake = false;
    };
  };

  # Coding agents and the MCP servers they share. Model providers that only
  # exist on some hosts (ry.ollama) register themselves.
  # ry.ai.onshape: Onshape CAD MCP server (needs the `onshape` secret).
  ry.ai = {
    provides.onshape = {
      includes = [ry.agenix];

      # dotenv-style: ONSHAPE_ACCESS_KEY=... / ONSHAPE_SECRET_KEY=...
      # (keys from https://dev-portal.onshape.com/).
      nixos = {ageSecret, ...}: {
        age.secrets = ageSecret "onshape" {
          owner = "ryder";
          mode = "0400";
        };
      };

      homeManager = {
        osConfig,
        lib,
        pkgs,
        ...
      }: {
        programs.mcp.servers.onshape.command = lib.getExe (pkgs.writeShellScriptBin "onshape-mcp" ''
          set -a
          . ${osConfig.age.secrets.onshape.path}
          set +a
          exec ${lib.getExe' pkgs.uv "uvx"} \
            --from git+https://github.com/hedless/onshape-mcp@v0.4.0 onshape-mcp
        '');
      };
    };

    # ry.ai.remote-control: keep Codex's app-server up with remote control on,
    # so paired devices can reach it at any time, not only while the desktop
    # app is connected over SSH. Pair once with `codex remote-control pair`.
    # Pairing goes through OpenAI's relay, so a paired device can run Codex
    # here as this user.
    # Starts at boot, since ryder lingers (users/ryder.nix).
    provides.remote-control = {
      homeManager = {
        lib,
        pkgs,
        ...
      }: {
        systemd.user.services.codex-remote-control = {
          Unit = {
            Description = "Codex app-server with remote control";
            After = ["network-online.target"];
            Wants = ["network-online.target"];
          };
          Service = {
            # What `codex remote-control start` would spawn, kept in the
            # foreground for systemd. It owns the shared control socket, so
            # `codex remote-control pair` and the desktop app's SSH proxy both
            # reach it. (`remote-control --no-daemon` opens a private socket
            # that `pair` can't find.) Needs `codex login` on this host.
            ExecStart = "${lib.getExe inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.codex} app-server --remote-control --listen unix://";
            Restart = "always";
            RestartSec = 5;
            # User services get a bare PATH; Codex wants bubblewrap and git,
            # and its shell tools should see the user's profile.
            Environment = "PATH=${lib.makeBinPath [pkgs.bubblewrap pkgs.git]}:/etc/profiles/per-user/ryder/bin:/run/current-system/sw/bin";
          };
          Install.WantedBy = ["default.target"];
        };
      };
    };

    nixos.nix.settings = {
      substituters = ["https://cache.numtide.com"];
      trusted-public-keys = ["niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="];
    };

    nixos.nixpkgs.overlays = [
      # aioboto3/fastmcp installCheck tests fail with "Duplicate 'Server'
      # header" on newer aiohttp; both are pulled in by mcp-nixos.
      (_final: prev: {
        python313 = prev.python313.override {
          packageOverrides = _pyFinal: pyPrev: {
            aioboto3 = pyPrev.aioboto3.overrideAttrs (_: {doInstallCheck = false;});
            fastmcp = pyPrev.fastmcp.overrideAttrs (_: {doInstallCheck = false;});
          };
        };
      })
    ];

    homeManager = {
      config,
      lib,
      pkgs,
      ...
    }: let
      agents = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
    in {
      programs = {
        mcp = {
          enable = true;
          servers = {
            nixos.command = "${pkgs.mcp-nixos}/bin/mcp-nixos";
            duckduckgo = {
              command = lib.getExe' pkgs.uv "uvx";
              args = ["duckduckgo-mcp-server"];
            };
          };
        };

        claude-code = {
          enable = true;
          enableMcpIntegration = true;
          package = agents.claude-code;
          skills.humanizer = inputs.humanizer.outPath;
          lspServers.rust-analyzer = {
            command = "rust-analyzer";
            extensionToLanguage.".rs" = "rust";
          };
          settings = {
            preferredNotifChannel = "terminal_bell";
            statusLine = {
              type = "command";
              command = "bash ${config.home.homeDirectory}/.claude/statusline-command.sh";
            };
          };
        };

        opencode = {
          enable = true;
          enableMcpIntegration = true;
          package = agents.opencode;
        };

        codex = {
          enable = true;
          enableMcpIntegration = true;
          # Merge the MCP servers into a writable config.toml on activation, so
          # the ChatGPT/Codex app can save its own settings (theme, pet, ...).
          mutableSettings = true;
          package = agents.codex;
        };

        pi-coding-agent = {
          enable = true;
          package = agents.pi;
        };
      };

      # Plugins outside programs.mcp (e.g. browser-use) expect uvx on PATH.
      home.packages = [pkgs.uv];

      home.file.".claude/statusline-command.sh" = {
        executable = true;
        text = ''
          #!/usr/bin/env bash
          # Claude Code status line, mirroring the Starship Catppuccin Mocha prompt.

          input=$(cat)

          cwd=$(echo "$input" | jq -r '.workspace.current_dir // .cwd // empty')
          model=$(echo "$input" | jq -r '.model.display_name // empty')
          used=$(echo "$input" | jq -r '.context_window.used_percentage // empty')
          five_hour=$(echo "$input" | jq -r '.rate_limits.five_hour.used_percentage // empty')
          seven_day=$(echo "$input" | jq -r '.rate_limits.seven_day.used_percentage // empty')

          blue='\033[38;2;137;180;250m'
          lavender='\033[38;2;180;190;254m'
          yellow='\033[38;2;249;226;175m'
          peach='\033[38;2;250;179;135m'
          reset='\033[0m'

          if [ -n "$cwd" ]; then
              home="$HOME"
              short_cwd="''${cwd/#$home/~}"
          else
              short_cwd="?"
          fi

          parts=""
          parts="''${parts}$(printf "''${blue} ''${lavender}''${short_cwd}''${reset}")"

          if [ -n "$model" ]; then
              parts="''${parts}  $(printf "''${blue}''${model}''${reset}")"
          fi

          if [ -n "$used" ]; then
              used_int=$(printf '%.0f' "$used")
              parts="''${parts}  $(printf "''${yellow}ctx:''${used_int}%%''${reset}")"
          fi

          if [ -n "$five_hour" ]; then
              five_int=$(printf '%.0f' "$five_hour")
              parts="''${parts}  $(printf "''${peach}5h:''${five_int}%%''${reset}")"
          fi
          if [ -n "$seven_day" ]; then
              week_int=$(printf '%.0f' "$seven_day")
              parts="''${parts}  $(printf "''${peach}7d:''${week_int}%%''${reset}")"
          fi

          printf "%b" "$parts"
        '';
      };
    };
  };
}
