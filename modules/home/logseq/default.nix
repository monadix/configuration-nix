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

  # Logseq only picks up entries of `~/.logseq/plugins` whose Dirent reports
  # `isDirectory()`, which is false for symlinks, so the pinned trees have to
  # be copied in place instead of linked. `.nix-store-path` records the source
  # the copy came from, and the copy is refreshed when that source changes.
  home.activation.logseqPlugins = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    sync_plugin() {
      source=$1
      target=$2
      marker="$target/.nix-store-path"

      if [ -d "$target" ] && [ ! -L "$target" ] && [ "$(cat "$marker" 2>/dev/null)" = "$source" ]; then
        return 0
      fi

      if [ -L "$target" ]; then
        $DRY_RUN_CMD rm -f "$target"
      elif [ -d "$target" ]; then
        $DRY_RUN_CMD chmod -R u+w "$target"
        $DRY_RUN_CMD rm -rf "$target"
      fi

      $DRY_RUN_CMD mkdir -p "$target"
      $DRY_RUN_CMD cp -r ''${source}/. "$target"/
      $DRY_RUN_CMD chmod -R u+w "$target"
      $DRY_RUN_CMD printf '%s\n' "$source" > "$marker"
    }

    ${lib.concatStrings (lib.mapAttrsToList (id: source: ''
      sync_plugin ${source} "$HOME/.logseq/plugins/${id}"
    '') plugins)}
  '';
}
