{inputs, ...}: {
  flake-file.inputs.hush.url = "github:UMCEKO/hush";

  ry.audio = {
    nixos = {pkgs, ...}: {
      security.rtkit.enable = true;
      services.pulseaudio.enable = false;
      services.pipewire = {
        enable = true;
        alsa.enable = true;
        alsa.support32Bit = true;
        pulse.enable = true;

        # Disable automatic HSP/HFP switching (AirPods).
        wireplumber.extraConfig."11-bluetooth-policy" = {
          "wireplumber.settings" = {
            "bluetooth.autoswitch-to-headset-profile" = false;
          };
        };
      };
      environment.systemPackages = [pkgs.pulseaudioFull];
    };

    homeManager = {
      lib,
      osConfig,
      pkgs,
      stablePkgs,
      ...
    }: let
      enableHush =
        pkgs.stdenv.hostPlatform.system == "x86_64-linux"
        && builtins.elem "nvidia" osConfig.services.xserver.videoDrivers;
    in {
      imports = [inputs.hush.homeManagerModules.default];
      services.hush.enable = enableHush;
      # The GUI downloads Maxine on first launch. Avoid restarting hushd
      # repeatedly until the runtime used by the upstream unit is ready.
      systemd.user.services.hush = lib.mkIf enableHush {
        Unit.ConditionPathExists = "%h/.local/share/hush/sdk/2.1.0/.verified";
      };

      home.packages = with pkgs; [
        pavucontrol
        playerctl
        stablePkgs.pamixer
      ];
      services.playerctld.enable = true;
      programs.cava.enable = true;
    };
  };
}
