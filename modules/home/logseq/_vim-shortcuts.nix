{
  pkgs,
  inputs,
  # Empty hash makes Nix report the expected value, which
  # `just update-logseq-vim-deps` writes back into pnpm-deps.nix.
  hash ? import ./_pnpm-deps.nix,
}:
let
  inherit (pkgs) lib;

  src = inputs.logseq-vim-shortcuts;
in
pkgs.stdenv.mkDerivation {
  pname = "logseq-vim-shortcuts";
  version = (lib.importJSON "${src}/package.json").version;

  inherit src;

  pnpmDeps = pkgs.fetchPnpmDeps {
    inherit src;
    pname = "logseq-vim-shortcuts";
    pnpm = pkgs.pnpm_10;
    fetcherVersion = 5;
    hash = hash;
  };

  nativeBuildInputs = [
    pkgs.nodejs
    pkgs.pnpm_10
    pkgs.pnpmConfigHook
  ];

  # The repository ships sources only; its build script bundles `dist/` with
  # the manifest, icon and license that Logseq expects in a plugin directory.
  buildPhase = ''
    runHook preBuild
    pnpm run build
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp -r dist/. $out/
    runHook postInstall
  '';
}
