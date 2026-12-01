{
  description = "Effectorio: drive a headless Factorio server from typed EYG programs";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      factorioVersion = "2.1.25";
      systems = [
        "aarch64-darwin"
        "x86_64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # Factorio only ships a headless server for x86_64 Linux. On other hosts,
      # scripts/server runs the unpacked tarball in an amd64 container instead.
      packages.x86_64-linux =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
        in
        rec {
          factorio-headless = pkgs.factorio-headless.overrideAttrs (_: {
            version = factorioVersion;
            src = pkgs.fetchurl {
              name = "factorio-headless_linux_${factorioVersion}.tar.xz";
              url = "https://factorio.com/get-download/${factorioVersion}/headless/linux64";
              hash = "sha256-eNovWqmengr3WG1r+CwEqukRZdUwNnINq7JuhVaI864=";
            };
          });
          default = factorio-headless;
        };

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.beamPackages.elixir
            pkgs.beamPackages.erlang
            pkgs.gleam
            pkgs.beamPackages.rebar3
          ];

          # Keep Mix/Hex state (including the mix_gleam archive) per checkout so
          # it matches the shell's Elixir instead of a globally installed one.
          shellHook = ''
            export MIX_HOME="$PWD/.nix-mix"
            export HEX_HOME="$PWD/.nix-hex"
            export MIX_REBAR3="${pkgs.beamPackages.rebar3}/bin/rebar3"
            export PATH="$MIX_HOME/bin:$MIX_HOME/escripts:$PATH"
            export ERL_AFLAGS="-kernel shell_history enabled"
          '';
        };
      });
    };
}
