# The app-secrets renderer (render.py). Its unit tests run as part of the build, so a broken
# renderer never reaches a host. Build alone: nix-build -E 'with import <nixpkgs> {}; callPackage ./package.nix {}'
{
  lib,
  stdenvNoCC,
  python3,
}:
stdenvNoCC.mkDerivation {
  pname = "app-secrets-render";
  version = "1";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./render.py
      ./test_render.py
    ];
  };
  dontBuild = true;
  doCheck = true;
  checkPhase = ''
    runHook preCheck
    ${python3.interpreter} -B -m unittest test_render
    runHook postCheck
  '';
  installPhase = ''
    install -Dm444 render.py $out/render.py
  '';
  passthru.python = python3;
}
