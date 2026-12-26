{
  description = "Chell's NixOS and Home Manager configuration";

  inputs = {
    assets.url = "github:monadix/assets";

    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    nixpkgs-stable.url = "github:NixOS/nixpkgs/26.11";

    webkit-dev.url = "github:monadix/webkitgtk-4.1-libwebrtc-nix";

    telescope-orgmode = {
      url = "github:nvim-orgmode/telescope-orgmode.nvim";
      flake = false;
    };

    pi-universal-usage = {
      url = "github:monadix/pi-universal-usage";
      flake = false;
    };

    logseq-flow-nord = {
      url = "github:henices/logseq-flow-nord";
      flake = false;
    };

    logseq-markdown-url-copy-plugin = {
      url = "github:sosuisen/logseq-markdown-url-copy-plugin";
      flake = false;
    };

    logseq-vim-shortcuts = {
      url = "github:vipzhicheng/logseq-plugin-vim-shortcuts";
      flake = false;
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    freesmlauncher = {
      url = "github:freesmteam/freesmlauncher";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    c3c = {
      url = "github:c3lang/c3c";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    import-tree.url = "github:vic/import-tree";
  };

  outputs = inputs @ {
    nixpkgs,
    nixpkgs-stable,
    sops-nix,
    home-manager,
    import-tree,
    ...
  }:
  let
    inherit (nixpkgs) lib;

    system = "x86_64-linux";

    pkgs = import nixpkgs {
      inherit system;

      config.allowUnfree = true;
    };

    pkgsStable = nixpkgs-stable.legacyPackages.${system};

    # Every module receives the flake inputs. Packages still come from `pkgs`
    # and `pkgsStable`; `inputs` is for sources, module sets, and archives.
    args = {
      inherit system pkgsStable inputs;
    };

    hostNames = builtins.attrNames (lib.filterAttrs
      (name: type: type == "directory" && !(lib.hasPrefix "_" name))
      (builtins.readDir ./hosts));

    has = part: name: builtins.pathExists (./hosts/${name}/${part});

    homeModule = name: {
      imports = [
        (import-tree ./modules/home)
        sops-nix.homeManagerModules.sops
      ] ++ lib.optionals (has "home" name) [ (import-tree ./hosts/${name}/home) ];

      _module.args = args;
    };

    systemModule = name: {
      imports = [ (import-tree ./modules/system) ]
        ++ lib.optionals (has "system" name) [ (import-tree ./hosts/${name}/system) ];
    };

    mkHome = name: home-manager.lib.homeManagerConfiguration {
      inherit pkgs;

      modules = [ (homeModule name) ];
    };

    mkSystem = name: nixpkgs.lib.nixosSystem {
      inherit system;

      specialArgs = args;

      modules = [
        (systemModule name)
        sops-nix.nixosModules.sops
        home-manager.nixosModules.home-manager
        {
          home-manager = {
            useGlobalPkgs = true;
            useUserPackages = true;
            users.monadix = homeModule name;
          };
        }
      ];
    };
  in
  {
    nixosConfigurations = builtins.listToAttrs (map
      (name: { inherit name; value = mkSystem name; })
      (builtins.filter (has "system") hostNames));

    homeConfigurations = builtins.listToAttrs (map
      (name: { inherit name; value = mkHome name; })
      (builtins.filter (has "home") hostNames));

    devShells.${system}.pi-extensions = pkgs.mkShell {
      packages = [ pkgs.nodejs ];
    };

    packages.${system} = {
      pi-extensions-manifest =
        (import ./modules/home/agents/pi/extensions/_bundle.nix {
          inherit pkgs inputs;
          checkLockfile = false;
        }).npmRoot;

      # Builds with an empty hash so `just update-logseq-vim-deps` can pick up the
      # dependency hash the pnpm fetcher expects for the locked lockfile.
      logseq-vim-pnpm-deps =
        (import ./modules/home/logseq/_vim-shortcuts.nix {
          inherit pkgs inputs;
          hash = "";
        }).pnpmDeps;
    };
  };
}
