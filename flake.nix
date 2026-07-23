{
  description = "A very basic flake";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    nix-gl-host.url = "github:numtide/nix-gl-host";
  };

  outputs =
    {
      self,
      nixpkgs,
      nix-gl-host,
    }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        config = {
          allowUnfree = true;
        };
      };

      nix-gl-host-pkg = nix-gl-host.defaultPackage.x86_64-linux;
      rEnv = pkgs.rWrapper.override {
        packages = with pkgs.rPackages; [
          tidyverse
          languageserver
        ];
      };
      rPlotsEnv = pkgs.rWrapper.override {
        packages = with pkgs.rPackages; [
          ggplot2
          dplyr
          purrr
          readr
          tidyr
          forcats
          stringr
          tibble
          scales
        ];
      };
    in
    {
      devShells.${system} = {
        default = pkgs.mkShell {
          packages = [
            rEnv
            pkgs.just
            pkgs.gcc
            pkgs.clang-tools
            pkgs.autoAddDriverRunpath
            pkgs.cudatoolkit
            pkgs.cudaPackages_13.nsight_systems
            pkgs.cudaPackages_13.nsight_compute
            nix-gl-host-pkg

          ];
        };
        plots = pkgs.mkShell {
          packages = [ rPlotsEnv ];
        };
      };
    };
}
