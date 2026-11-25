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
    cat > hello.t <<'EOF'
    (herald hello)
    (define (sq x) (* x x))
    (define (sum-sq n) (do ((i 0 (+ i 1)) (s 0 (+ s (sq i)))) ((= i n) s)))
    EOF

    # The garbage collector runs while BUILD makes its lists.
    ${t}/bin/t > out <<'EOF'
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
in
t
