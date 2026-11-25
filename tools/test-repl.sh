#!/bin/sh
# Check that T evaluates, compiles and loads, survives garbage collection,
# and exits at the end of its input.
#
#   test-repl.sh COMMAND...    COMMAND runs T, such as `qemu-sparc t.elf`,
#                              with TSYSTEM set to the tsystem directory
set -eu

dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"

cat > hello.t <<'END'
(herald hello)
(define (sq x) (* x x))
(define (sum-sq n) (do ((i 0 (+ i 1)) (s 0 (+ s (sq i)))) ((= i n) s)))
END

# The garbage collector runs while BUILD makes its lists.
timeout 600 "$@" > out <<'END' || { cat out; echo 'T did not exit at end of input'; exit 1; }
(+ 1 2)
(expt 2 100)
(sqrt 2.0)
(sin 1.0)
(compile-file "hello")
(load "hello.so")
(sum-sq 100)
(define (build n) (do ((i 0 (+ i 1)) (l '() (cons i l))) ((= i n) l)))
(list (length (build 300000)) (length (build 300000)))
END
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
