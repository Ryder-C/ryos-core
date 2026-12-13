{
  den,
  ry,
  ...
}: {
  ry.users.ryder = {
    includes = [
      den._.primary-user
      (den._.user-shell "fish")
      # Host aspects' homeManager content is projected onto this user.
      den._.host-aspects
      ry.agenix
    ];

    nixos = {config, ...}: {
      users.users.ryder = {
        description = "ryder";
        # Keep user services (libvirt sessions, timers) alive across logout.
        linger = true;
        # Read/write /dev/tpmrm0: the ChatGPT app keeps its device key there
        # when authorizing this machine to control other devices.
        extraGroups = ["tss"];
      };
      security.tpm2.enable = true;
      nix.settings.allowed-users = ["ryder"];
      nix.settings.trusted-users = ["ryder"];

      # ryder's SSH key is what agenix decrypts core secrets with.
      age.identityPaths = ["${config.users.users.ryder.home}/.ssh/id_ed25519"];
    };

    homeManager.programs.ssh = {
      enable = true;
      # Skip HM's deprecated implicit `Host *` defaults.
      enableDefaultConfig = false;
      matchBlocks.voron = {
        hostname = "voron0.local";
        user = "pi";
      };
      # Home server, reached over Tailscale (MagicDNS).
      matchBlocks.fornax = {
        hostname = "fornax.stork-mulley.ts.net";
        user = "ryder";
      };
    };
  };
}
