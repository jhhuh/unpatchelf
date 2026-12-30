{ archive, task }:
task {
  name = "rebuilt-openssh-server.deb";
  pool = archive.build;
  inputs = archive.source;
  script = ./rebuild.sh;
  extra = ''
    test "$(dpkg-deb -f "$out" Package)" = openssh-server
  '';
}
