# Pi extension definitions. `package.json` is generated from this file at build
# time; regenerate `package-lock.json` with `just update-pi-extensions` after
# changing an entry.
{
  name = "home-manager-pi-extensions";
  version = "1.0.0";

  # Registry version ranges, or GitHub archives taken from the flake input of
  # the same name. `just update` bumps those revisions and the lockfile
  # together; after a bare `nix flake update`, run `just lock-pi-extensions`.
  deps = {
    "@narumitw/pi-goal" = "latest";
    pi-blackhole = "latest";
    pi-cliproxyapi-provider = "latest";
    pi-subagents = "latest";
    pi-universal-usage = {
      owner = "monadix";
      repo = "pi-universal-usage";
    };
    pi-vim = "latest";
    pi-web-access = "latest";
  };
}
