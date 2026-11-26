# A T compiler that happens to run on SunOS: a prebuilt SunOS binary of T,
# such as Yale's st or xt, run unmodified in QEMU, on SunOS (sunos.nix) or,
# if the binary is statically linked, on NetBSD (netbsd.nix): sunos is
# either one.
#
#   run { name; inputs ? []; forms; heap ? 16000000; env ? {}; install ? ""; }
#
# is a derivation like mkDerivation's: it copies the directories in inputs
# into a build directory, /t, and there, with the variables in env set, runs
# T with heaps of heap bytes once for each string in forms, reading the
# forms and then (exit); then install, a shell script like installPhase,
# copies what is wanted into $out. The output also has build.log, T's
# output. It fails if T fails or reports an error.
{
  pkgs,
  sunos,
  t,
}:
let
  # TSYSTEM, where T looks for its fix file, unless env sets it.
  bin = pkgs.runCommand "t-sunos-bin" { } ''
    install -Dm755 ${t} $out/.t/t
  '';
in
{
  run =
    {
      name,
      inputs ? [ ],
      forms,
      heap ? 16000000,
      env ? { },
      install ? "",
    }:
    sunos.run {
      inherit name;
      inputs = [ bin ] ++ inputs;
      script = ''
        set -e
        TSYSTEM=/t/.t
        export TSYSTEM
        ${pkgs.lib.concatStrings (
          pkgs.lib.mapAttrsToList (n: v: "${n}=${pkgs.lib.escapeShellArg v}\nexport ${n}\n") env
        )}
        : > $out/build.log
        t() {
          echo "$1 (exit)" | /t/.t/t -h ${toString heap} > /t/.t/log 2>&1 || { cat /t/.t/log; exit 1; }
          cat /t/.t/log >> $out/build.log
          if grep '^\*\* Error' /t/.t/log; then exit 1; fi
        }
        ${pkgs.lib.concatMapStrings (f: "t ${pkgs.lib.escapeShellArg f}\n") forms}
        ${install}
      '';
    };
}
