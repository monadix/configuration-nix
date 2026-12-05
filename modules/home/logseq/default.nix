{
  pkgs,
  inputs,
  lib,
  ...
}:
let
  plugins = {
    # Directory names are plugin ids: Logseq keys `settings/<id>.json` and
    # `pinnedToolbarItems` off them, so they must stay stable.
    "logseq-flow-nord-theme" = inputs.logseq-flow-nord;
    "logseq-markdown-url-copy-plugin" = inputs.logseq-markdown-url-copy-plugin;
    "logseq-vim-shortcuts" = import ./_vim-shortcuts.nix { inherit pkgs inputs; };
  };

  # Logseq renders its own UI state into these files, so they cannot be store
  # links. Seed them while they are absent or still the empty `{}` that Logseq
  # creates on first start, and leave any edited file alone afterwards.
  seeds = {
    ".config/Logseq/configs.edn" = pkgs.writeText "logseq-configs.edn" ''
      {:server/mcp-enabled? false}
    '';

    ".logseq/preferences.json" = pkgs.writeText "logseq-preferences.json" (builtins.toJSON {
      externals = [ ];
      pinnedToolbarItems = [ "logseq-vim-shortcuts:vim-shortcuts-marks" ];
    });

    ".logseq/settings/logseq-vim-shortcuts.json" = ./logseq-vim-shortcuts.json;
  };
in
{
  home.packages = [ pkgs.logseq_2 ];

  xdg.mimeApps.defaultApplications."x-scheme-handler/logseq" = "Logseq.desktop";

  home.file = lib.mapAttrs' (id: source: lib.nameValuePair ".logseq/plugins/${id}" { inherit source; }) plugins;

  home.activation.logseqDefaults = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    seed_if_default() {
      source=$1
      target=$2

      if [ -e "$target" ] && [ -n "$(tr -d '[:space:]' < "$target")" ] && [ "$(tr -d '[:space:]' < "$target")" != "{}" ]; then
        return 0
      fi

      $DRY_RUN_CMD mkdir -p "$(dirname "$target")"
      $DRY_RUN_CMD install -m 644 "$source" "$target"
    }

    ${lib.concatStrings (lib.mapAttrsToList (path: source: ''
      seed_if_default ${source} "$HOME/${path}"
    '') seeds)}
  '';
}
