{
  config,
  pkgs,
  ...
}:
{
  home.packages = [ pkgs.glab ];

  sops.secrets = {
    gh-cli-token = { };
    gitlab-token = { };
  };

  sops.templates."gh-hosts.yml".content = ''
    github.com:
      user: monadix
      oauth_token: ${config.sops.placeholder.gh-cli-token}
      git_protocol: ssh
  '';

  # glab refuses any mode other than 0600 for its config file.
  sops.templates."glab-config.yml" = {
    mode = "0600";
    content = ''
      host: gitlab.internal.madrigal.ru
      git_protocol: ssh
      editor: nvim
      hosts:
        gitlab.internal.madrigal.ru:
          token: ${config.sops.placeholder.gitlab-token}
    '';
  };

  xdg.configFile = {
    "gh/hosts.yml".source =
      config.lib.file.mkOutOfStoreSymlink config.sops.templates."gh-hosts.yml".path;

    "glab-cli/config.yml".source =
      config.lib.file.mkOutOfStoreSymlink config.sops.templates."glab-config.yml".path;
  };

  programs = {
    git = {
      enable = true;

      settings.user = {
        name = "monadix";
        email = "arsenijalfeev@gmail.com";
      };

      signing.format = null;
    };

    gh.enable = true;
  };
}
