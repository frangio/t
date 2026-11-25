(herald tfix13 (env tsys))

;;; T loads this file at startup, as TSYSTEM/tfix<edit>.t.

;;; At end of input the top-level REPL says to use (EXIT) and reads again,
;;; forever when the input is not a terminal. Exit instead.
(set **up** exit)

;;; Printing a float below about 1e-292 never finished. SCALE-EXPT-AUX
;;; estimated the decimal exponent from the exponent of the 53-bit integer
;;; mantissa, 16 digits too small, so scaling up by (EXPT TEN (FX- -1 E))
;;; overflowed to infinity and the loop that corrects the estimate never
;;; ended. This is the original from pfloat.t with the estimate taken from
;;; the exponent of the float itself, and with the loop that scales up by
;;; 10 at a time doing so; it multiplied by 10, 100, 1000 ... instead.
(define (scale-expt-aux x zero one ten one-tenth log10-of-2)
  (receive (#f #f exponent)
           (integer-decode-float x)
    (if (fl= x zero)
        (return zero 1)
        (let* ((e (flonum->fixnum (fl* (fixnum->flonum (fx+ exponent 52))
                                       log10-of-2)))
               (x (if (fx< e 0)                ;For the end ranges.
                      (* (* x ten) (expt ten (fx- -1 e)))
                      (/ (/ x ten) (expt ten (fx-  e 1))))))
          (do ((d ten (* d ten))
               (y x (/ x d))
               (e e (fx+ 1 e)))
              ((< y one)
               (do ((z y (* z ten))
                    (e e (fx- e 1)))
                   ((>= z one-tenth) (return z e)))))))))
