(herald tfix19 (env tsys))

;;; T loads this file at startup, as TSYSTEM/tfix<edit>.t.

;;; At end of input the top-level REPL says to use (EXIT) and reads again,
;;; forever when the input is not a terminal. Exit instead.
(set **up** exit)
