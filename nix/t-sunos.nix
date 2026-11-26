# Evaluates T expressions using a SunOS T binary (`t`) inside the NetBSD/sparc
# VM. Each string in `forms` is evaluated in a fresh T process, followed by
# `install` to populate $out.
{
  pkgs,
  netbsd,
  t,
}:
let
  # Placed in .t so /t/.t can also serve as a default TSYSTEM directory.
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
    netbsd.run {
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
          # T exits 0 on evaluation errors, so check its output too.
          if grep '^\*\* Error' /t/.t/log; then exit 1; fi
        }
        ${pkgs.lib.concatMapStrings (f: "t ${pkgs.lib.escapeShellArg f}\n") forms}
        ${install}
      '';
    };
}
