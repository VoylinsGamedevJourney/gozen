{
  lib,
  stdenv,

  version ? "unstable",

  target ? "release",

  scons,
  python3,
  autoPatchelfHook,
  ffmpeg-full,
}:
let
  arch = "x86_64";
  platform = "linux";
  ffmpegPath = "./gozen_ffmpeg/bin/${platform}_${arch}";
in
stdenv.mkDerivation {
  pname = "gde-gozen";
  inherit version;

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./core
    ];
  };

  nativeBuildInputs = [
    scons
    python3
    autoPatchelfHook
  ];

  buildInputs = [ ffmpeg-full ];

  preBuild = ''
    cd ./core

    mkdir -p ${ffmpegPath}

    cp -dr ${ffmpeg-full.dev}/include ${ffmpegPath}/include
    cp -dr ${ffmpeg-full.lib}/lib ${ffmpegPath}/lib
  '';

  buildPhase = ''
    runHook preBuild

    scons \
      -j$NIX_BUILD_CORES \
      platform=linux \
      arch=${arch} \
      target=template_${target} \
      use_system=yes

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out/lib
    cp -r ../bin/* $out/lib/

    runHook postInstall
  '';

  meta = {
    description = "Video playback addon for the Godot game engine";
    homepage = "https://gozen.voylin.com/";
    license = lib.licenses.lgpl21Plus;
    platforms = [ "${arch}-${platform}" ];
  };
}
