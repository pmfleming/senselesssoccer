{
  description = "Odin Performance Lens: speed review for interactive Odin programs";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      devShells.${system} = {
        default = pkgs.mkShell { packages = with pkgs; [ odin ols ]; };

        # Adds a compositor that can run without a display, so that a real
        # terminal can be measured without opening a window on the desktop.
        terminal = pkgs.mkShell { packages = with pkgs; [ odin cage ghostty ]; };
      };
    };
}
