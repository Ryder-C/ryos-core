{inputs, ...}: {
  # Not following our nixpkgs: Determinate pins its own so its binary cache
  # has the builds.
  flake-file.inputs.determinate.url = "https://flakehub.com/f/DeterminateSystems/determinate/*";

  # Determinate Nix in place of upstream nix, with determinate-nixd managing
  # the daemon. ry.nix's nix.settings still apply.
  ry.determinate.nixos = {
    imports = [inputs.determinate.nixosModules.default];

    nix.settings = {
      extra-substituters = ["https://install.determinate.systems"];
      extra-trusted-public-keys = ["cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM="];
    };
  };
}
