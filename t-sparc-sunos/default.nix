# Prebuilt February 1993 SunOS/SPARC T (`st`), runnable in Nix derivations via
# NetBSD/sparc's COMPAT_SUNOS emulation (`run`).
{ pkgs, sparc-tar }:
let
  netbsd = import ./netbsd { inherit pkgs; };

  st = pkgs.runCommand "st-3.1" { } ''
    gzip -dc ${sparc-tar} | tar -xOf - st > $out
  '';

  # Placed in .t so /t/.t can also serve as a default TSYSTEM directory.
  bin = pkgs.runCommand "t-sunos-bin" { } ''
    install -Dm755 ${st} $out/.t/t
  '';
in
{
  inherit netbsd st;

  # Evaluates each string in `forms` in a fresh SunOS T process inside the
  # NetBSD/sparc VM, then runs `install` to populate $out.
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
