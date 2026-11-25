# T 3.1: the SPARC executable (xt) linked with the runtime in runtime/,
# run under QEMU's SPARC user mode emulator.
#
#   $out/lib/t/t.elf   xt and the runtime as one 32-bit SPARC Linux program
#   $out/bin/t         runs t.elf with qemu-sparc, passing its arguments on
#
# passthru.tests.repl checks that the REPL evaluates, compiles and loads.
{
  lib,
  stdenvNoCC,
  runCommand,
  runtimeShell,
  gnumake,
  qemu-user,
  sparc-toolchain,
  newlib,
  compiler-rt,
  xt,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "t";
  version = "3.1";

  src = lib.fileset.toSource {
    root = ../runtime;
    fileset = lib.fileset.difference ../runtime (lib.fileset.maybeMissing ../runtime/build);
  };

  nativeBuildInputs = [ gnumake sparc-toolchain ];

  makeFlags = [
    "XT=${xt}"
    "NEWLIB=${newlib}"
    "COMPILER_RT=${compiler-rt}"
  ];

  installPhase = ''
    runHook preInstall
    install -Dm755 build/t.elf -t $out/lib/t
    mkdir -p $out/bin
    cat > $out/bin/t <<EOF
    #!${runtimeShell}
    exec ${qemu-user}/bin/qemu-sparc $out/lib/t/t.elf "\$@"
    EOF
    chmod +x $out/bin/t
    runHook postInstall
  '';

  # t.elf is a SPARC program; the host's strip and patchelf don't apply.
  dontFixup = true;

  passthru.tests.repl = runCommand "t-test-repl" { } ''
    cat > hello.t <<'EOF'
    (herald hello)
    (define (sq x) (* x x))
    (define (sum-sq n) (do ((i 0 (+ i 1)) (s 0 (+ s (sq i)))) ((= i n) s)))
    EOF

    # The garbage collector runs while BUILD makes its lists.
    ${finalAttrs.finalPackage}/bin/t > out <<'EOF'
    (+ 1 2)
    (expt 2 100)
    (sqrt 2.0)
    (sin 1.0)
    (compile-file "hello")
    (load "hello.so")
    (sum-sq 100)
    (define (build n) (do ((i 0 (+ i 1)) (l '() (cons i l))) ((= i n) l)))
    (list (length (build 300000)) (length (build 300000)))
    (exit)
    EOF
    cat out

    for expected in \
        '> 3' \
        '> 1267650600228229401496703205376' \
        '> 1.4142135623730951' \
        '> 0.8414709848078965' \
        '> 328350' \
        '> (300000 300000)'; do
      grep -qxF -- "$expected" out || { echo "missing: $expected"; exit 1; }
    done
    if grep -q 'Error' out; then echo 'T reported an error'; exit 1; fi
    touch $out
  '';

  meta = {
    description = "T 3.1, Yale's Scheme dialect, running under qemu-sparc";
    mainProgram = "t";
    platforms = [ "x86_64-linux" ];
  };
})
