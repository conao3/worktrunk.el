{
  description = "Worktrunk integration for Emacs";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    keg = {
      url = "github:conao3/keg.el";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.treefmt-nix.follows = "treefmt-nix";
    };
    elsmith = {
      url = "github:conao3/rust-elsmith";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.treefmt-nix.follows = "treefmt-nix";
    };
  };

  outputs = inputs @ {flake-parts, ...}:
    flake-parts.lib.mkFlake {inherit inputs;} {
      systems = ["x86_64-linux" "aarch64-darwin"];

      imports = [inputs.treefmt-nix.flakeModule];

      perSystem = {
        pkgs,
        system,
        ...
      }: let
        emacs = pkgs.emacs31;
        pkg = emacs.pkgs.trivialBuild {
          pname = "worktrunk";
          version = "0.0.1";
          src = pkgs.lib.cleanSourceWith {
            src = ./.;
            filter = path: _: baseNameOf path != "test";
          };
        };
        emacsWithPackage = emacs.pkgs.withPackages (_: [pkg]);
      in {
        packages.default = pkgs.writeShellApplication {
          name = "worktrunk";
          text = ''exec ${emacsWithPackage}/bin/emacs -Q --eval "(require 'worktrunk)" "$@"'';
        };

        devShells.default = pkgs.mkShell {
          packages = [
            emacs
            pkgs.git
            pkgs.gnumake
            pkgs.jq
            pkgs.worktrunk
            inputs.keg.packages.${system}.default
            (inputs.elsmith.packages.${system}.default.overrideAttrs { doCheck = false; })
          ];
        };

        treefmt = {
          programs.alejandra.enable = true;
        };
      };
    };
}
