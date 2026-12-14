{ 
  config,
  ...
}:
{
  sops = {
    defaultSopsFile = ../../secrets/home.yaml;

    age = {
      keyFile = "${config.home.homeDirectory}/.config/sops/age/keys.txt";
    };
  };
}
