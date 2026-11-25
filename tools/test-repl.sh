#!/bin/sh
# Check that T evaluates, compiles and loads, survives garbage collection,
# exits at the end of its input, handles signals, and sees waiting input.
#
#   test-repl.sh COMMAND...    COMMAND runs T, such as `qemu-sparc t.elf`,
#                              with TSYSTEM set to the tsystem directory
set -eu

dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"

expect() {
  for line in "$@"; do
    grep -qxF -- "$line" out || { cat out; echo "missing: $line"; exit 1; }
  done
}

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
(* 1e-300 1e-10)
(compile-file "hello")
(load "hello.so")
(sum-sq 100)
(define (build n) (do ((i 0 (+ i 1)) (l '() (cons i l))) ((= i n) l)))
(list (length (build 300000)) (length (build 300000)))
(time (sum-sq 1000))
END
cat out
expect \
    '> 3' \
    '> 1267650600228229401496703205376' \
    '> 1.4142135623730951' \
    '> 0.8414709848078965' \
    '> 9.999999999999969E-311' \
    '> 328350' \
    '> (300000 300000)'
if grep -q 'Error' out; then echo 'T reported an error'; exit 1; fi
awk '/^virtual time = / { ok = $4 < 60 } END { exit !ok }' out ||
  { echo 'TIME measured no virtual time'; exit 1; }

# A memory fault enters the error REPL.
timeout 60 "$@" > out <<'END'
(car ((*value t-implementation-env 'make-pointer) '(1) 100000000))
(+ 1 2)
END
expect '** Error: reference to non-existent memory' '>> 3'

# Ctrl-C while T waits for input breaks into a new REPL.
await() {
  i=0
  until grep -q -- "$1" out; do
    i=$((i + 1)); [ $i -lt 600 ] || { kill $pid; cat out; echo "no $1"; exit 1; }
    sleep 0.1
  done
}
mkfifo in
"$@" < in > out 2>&1 &
pid=$!
exec 3> in
await '^> '
sleep 1
kill -INT $pid
await '^Interrupt'

# CHAR-READY? sees a line that arrives while T is running.
echo "(block (read-char (standard-input)) (do () ((char-ready? (standard-input)) 'ready)))" >&3
sleep 1
echo '(+ 1 2)' >&3
await '^>> READY'
exec 3>&-
wait $pid
expect '>> 3'
