# compiler-rt's builtins for 32-bit SPARC: the helper routines clang emits
# calls to, such as 64-bit division. Built with compiler-rt's own CMake
# project, from the same LLVM release as the compiler.
#
# Installed as $out/lib/libclang_rt.builtins-sparc.a.
{
  stdenv,
  cmake,
  ninja,
  llvmPackages,
  sparc-toolchain,
}:
let
  src = llvmPackages.compiler-rt.src;
  cc = "${sparc-toolchain.clang}/bin/clang";
  target = "sparc-unknown-none-elf";
in
stdenv.mkDerivation {
  pname = "compiler-rt-builtins-sparc";
  inherit (llvmPackages.compiler-rt) version;

  dontUnpack = true;
  nativeBuildInputs = [ cmake ninja ];
  dontUseCmakeConfigure = true;

  configurePhase = ''
    runHook preConfigure
    cmake -G Ninja -S ${src}/compiler-rt/lib/builtins -B build \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_SYSTEM_NAME=Generic \
      -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
      -DCMAKE_C_COMPILER=${cc} \
      -DCMAKE_ASM_COMPILER=${cc} \
      -DCMAKE_C_COMPILER_TARGET=${target} \
      -DCMAKE_ASM_COMPILER_TARGET=${target} \
      -DCMAKE_C_FLAGS="${sparc-toolchain.cflags}" \
      -DCMAKE_AR=${sparc-toolchain}/bin/sparc-elf-ar \
      -DCMAKE_RANLIB=${sparc-toolchain}/bin/sparc-elf-ranlib \
      -DLLVM_CMAKE_DIR=${src}/llvm/cmake/modules \
      -DCOMPILER_RT_BAREMETAL_BUILD=ON \
      -DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON \
      -DCOMPILER_RT_BUILTINS_ENABLE_PIC=OFF
    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild
    ninja -C build
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm644 build/lib/generic/libclang_rt.builtins-sparc.a -t $out/lib
    runHook postInstall
  '';

  dontFixup = true;
}
