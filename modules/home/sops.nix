{ 
  config,
  ...
}:
{
  sops = {
    defaultSopsFile = ../../secrets/home.yaml;

    age = {
      keyFile = "${config.home.homeDirectory}/.config/sops/age/key.txt";
    };
  };
}
