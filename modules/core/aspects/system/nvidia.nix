let
  cudaOverlay = _final: prev: {
    btop = prev.btop.override {cudaSupport = true;};
    blender = prev.blender.override {cudaSupport = true;};
  };

  # Bambu Studio's 3D viewport (build plate) renders blank on Wayland with
  # NVIDIA's GL; this routes it through Mesa + zink.
  # https://github.com/NixOS/nixpkgs/issues/498311
  # The override makes it uncacheable (it's also unfree), so it always builds
  # locally; at ~2-3 GiB per cc1plus, 8 jobs OOM'd the 30 GiB desktop.
  # Capping NIX_BUILD_CORES in preBuild takes effect before ninja reads it.
  glOverlay = _final: prev: {
    bambu-studio =
      (prev.bambu-studio.override {withNvidiaGLWorkaround = true;}).overrideAttrs
      (old: {
        preBuild =
          (old.preBuild or "")
          + ''
            export NIX_BUILD_CORES=$(( NIX_BUILD_CORES < 4 ? NIX_BUILD_CORES : 4 ))
          '';
      });
  };
in {
  # Reads host facts: nvidia.open (bool) and nvidia.driver (nvidiaPackages attr).
  ry.nvidia = {
    nixos = {
      host,
      config,
      ...
    }: {
      # NixOS CUDA team's cache: cache.nixos.org skips CUDA builds, so without
      # this ollama-cuda and friends compile locally.
      nix.settings = {
        substituters = ["https://cache.nixos-cuda.org"];
        trusted-public-keys = ["cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="];
      };

      services.xserver.videoDrivers = ["nvidia"];

      environment.sessionVariables = {
        GBM_BACKEND = "nvidia-drm";
        __GLX_VENDOR_LIBRARY_NAME = "nvidia";
        LIBVA_DRIVER_NAME = "nvidia";
      };

      hardware.nvidia = {
        modesetting.enable = true;
        powerManagement.enable = true;
        powerManagement.finegrained = false;
        nvidiaSettings = true;
        inherit (host.nvidia) open;
        package = config.boot.kernelPackages.nvidiaPackages.${host.nvidia.driver};
      };

      boot.kernelParams = [
        "nvidia-drm.modeset=1"
        "nvidia-drm.fbdev=1"
      ];

      # stablePkgs picks this up too (defaults.nix shares the overlay list).
      nixpkgs.overlays = [cudaOverlay glOverlay];
    };

    homeManager = {pkgs, ...}: {
      home.packages = [pkgs.nvtopPackages.nvidia];
    };
  };
}
