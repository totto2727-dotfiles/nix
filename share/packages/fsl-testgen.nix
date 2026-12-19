{
  lib,
  rustPlatform,
  fetchFromGitHub,
  python3,
}:
let
  version = "0.1.0-unstable-2026-11-24";
  rev = "f800c5547d21e4a2d534e2ea3013bb56978b9fdf";
in
rustPlatform.buildRustPackage {
  pname = "fsl-testgen";
  inherit version;

  src = fetchFromGitHub {
    owner = "ymm-oss";
    repo = "fsl-testgen";
    inherit rev;
    hash = "sha256-BO3TvLg5nTRCTeAMkAWwEoNbTI/O0cHfXbaLF7tgyoE=";
  };

  cargoHash = "sha256-zaUEz/u0VmUUdzlqXufSUKVVGMf2SQ9srGZlyEvuTQs=";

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
