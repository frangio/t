# T 3.1: t.elf run under QEMU's SPARC user mode emulator.
{
  runCommand,
  runtimeShell,
  qemu-user,
  t-elf,
}:
let
  t =
    runCommand "t-3.1"
      {
        passthru.tests.repl = test;
        meta.mainProgram = "t";
      }
      ''
        mkdir -p $out/bin
        cat > $out/bin/t <<EOF
        #!${runtimeShell}
        exec ${qemu-user}/bin/qemu-sparc ${t-elf}/t.elf "\$@"
        EOF
        chmod +x $out/bin/t
      '';

  test = runCommand "t-test-repl" { } ''
    sh ${../tools/test-repl.sh} ${t}/bin/t
    touch $out
  '';
in
t
