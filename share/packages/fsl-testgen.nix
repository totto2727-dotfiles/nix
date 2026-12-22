{
  lib,
  rustPlatform,
  fetchFromGitHub,
  python3,
}:
let
  version = "0.2.1";
  rev = "v${version}";
in
rustPlatform.buildRustPackage {
  pname = "fsl-testgen";
  inherit version;

  src = fetchFromGitHub {
    owner = "ymm-oss";
    repo = "fsl-testgen";
    inherit rev;
    hash = "sha256-MM2Amgpq2T0RtOfDGEeio1po/zaBbhwfbGTlWe47mFo=";
  };

  cargoHash = "sha256-Ikha6PxUMV7uLCcp3gUHifm9ojhAbGbEH4bpymmwnsQ=";

  nativeCheckInputs = [
    (python3.withPackages (ps: [ ps.pytest ]))
  ];

  meta = {
    description = "Conformance-test generators for FSL specs";
    homepage = "https://github.com/ymm-oss/fsl-testgen";
    license = lib.licenses.asl20;
    mainProgram = "fsl-testgen";
    platforms = lib.platforms.linux ++ [ "aarch64-darwin" ];
  };
}
