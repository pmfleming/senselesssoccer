{
  description = "oqlens: code-quality evidence for Odin projects";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      devShells.${system}.default = pkgs.mkShell {
        # ols includes odinfmt.
        packages = with pkgs; [
          odin
          ols
          git
          kcov
        ];
      };
    };
}
