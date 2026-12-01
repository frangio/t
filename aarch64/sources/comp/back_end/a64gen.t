(herald a64gen)

;;; Copyright (c) 1985 Yale University
;;;     Authors: N Adams, R Kelsey, D Kranz, J Philbin, J Rees.
;;; This material was developed by the T Project at the Yale University Computer 
;;; Science Department.  Permission to copy this software, to redistribute it, 
;;; and to use it for any purpose is granted, subject to the following restric-
;;; tions and understandings.
;;; 1. Any copy made of this software must include this copyright notice in full.
;;; 2. Users of this software agree to make their best efforts (a) to return
;;;    to the T Project at Yale any improvements or extensions that they make,
;;;    so that these may be included in future releases; and (b) to inform
;;;    the T Project of noteworthy uses of this software.
;;; 3. All materials developed as a consequence of the use of this software
;;;    shall duly acknowledge such use, in accordance with the usual standards
;;;    of acknowledging credit in academic research.
;;; 4. Yale has made no warrantee or representation that the operation of
;;;    this software will be error-free, and Yale is under no obligation to
;;;    provide any services, by way of maintenance, update, or otherwise.
;;; 5. In conjunction with products arising from the use of this material,
;;;    there shall be no use of the name of the Yale University nor of any
;;;    adaptation thereof in any advertising, promotional, or sales literature
;;;    without prior written consent from Yale in each case.
;;;

;;; Code generation, from mipsgen.t.

;;; GENERATE-HANDLER The situation is that the object is in A1 and its template 
;;; is in TP.  The  operation is in P.  We must use only the register AN.                                 

(define (hacked-get-register node)
  (cond ((reg-node an) => kill))
  AN)

(define (generate-handler node obj)
  (let ((leaves (call-args (lambda-body ((call-arg 3) (lambda-body node)))))
        (methods (cdddr (call-args (lambda-body node)))))
    (cond ((null? methods)
           (generate-move nil-reg AN)
           (emit-br link-reg))
          (else
      (bind ((get-register hacked-get-register))
        (mark (lambda-self-var *heap-env*) A1)
        (generate-jump (car leaves))
        (let ((last ((call-arg 3) (lambda-body node))))
          (do ((l leaves (cdr l))
               (methods methods (cdr methods)))
              ((null? l)
               (emit-tag last)
	       (generate-move nil-reg AN)
               (emit-br link-reg)
               (clear-slots))
            (generate-handler-test obj (car l)
                                   (car methods)
                                   (if (null? (cdr l)) last (cadr l))))))))))

(define (generate-handler-test obj leaf method next)
  (emit-tag leaf)
  (let ((el-hacko (cons nil nil)))
  (emit-compare jump-op/jn= (->register nil (leaf-value leaf)) P next el-hacko)
    (emit-tag el-hacko))
  (lambda-queue method)
  (emit risc/add (handler-diff method obj) vector AN) ;entry point in vector
  (emit-br link-reg))



;;; %undefined-effect arg = A1
(define (generate-undefined-effect node)
  (let ((acc (lookup-value node (leaf-value ((call-arg 1) node)))))
    (generate-move acc A1)
    (generate-slink-jump slink/undefined-effect)
    (clear-slots)))

;;; %set vcell = parassign-extra

(define (generate-set node location value)
  (let ((access (if (lambda-node? value)        
		    (access/make-closure node value)
		    (->register node (leaf-value value)))))
    (protect-access access)
    (let ((loc (lookup node (get-lvalue (leaf-value location)) nil))
	  (hack1 (cons nil nil))
	  (hack2 (cons nil nil)))
	(release-access access)
	(generate-move loc parassign-extra)
	(generate-move access (reg-offset parassign-extra 2))
	(free-register node AN)
	(lock AN)
	(free-register node AN-1)
	(unlock AN)
	(emit risc/load 'ub (reg-offset parassign-extra 0) scratch)
	(emit-compare jump-op/jn= zero scratch hack1 hack2)
	(emit-tag hack1)                       
	(generate-slink-call slink/set)
	(generate-jump hack2)
	(emit-tag hack2))))


(define (generate-remove-state-object node)
  (let ((cont (car (call-args node))))
    (if (and (lambda-node? cont)
	     (not (lambda-rest-var cont))
	     (variable-refs (lambda-cont-var cont)))
	(mark-continuation node AN+1))))


(define (machine-num->register x reg)
  (emit-load-constant x reg))

;;; As on MIPS: the product of L-ACC / 4 and R-ACC, the quotient R-ACC /
;;; L-ACC as a fixnum, and the remainder, which has R-ACC's sign. LVAR is
;;; L-ACC's value when it is a fixnum literal.

(define (generate-multiply lvar l-acc r-acc t-reg)
  (cond ((fixnum? lvar)
	 (machine-num->register lvar scratch))
	(else
	 (emit risc/sra (machine-num 2) l-acc scratch)))
  (asemit a64/r3 (list op/madd-w (rnum t-reg) (rnum scratch) (nsrc r-acc)
		       31 0)))

(define (divide-operands lvar l-acc)
  (cond ((fixnum? lvar)
	 (generate-move-addressable lvar scratch)
	 scratch)
	(else l-acc)))

(define (generate-divide lvar l-acc r-acc t-reg)
  (let ((divisor (divide-operands lvar l-acc)))
    (asemit a64/r2 (list op2/sdiv (rnum scratch) (nsrc r-acc) (nsrc divisor)))
    (emit risc/sll (machine-num 2) scratch t-reg)))

(define (generate-remainder lvar l-acc r-acc t-reg)
  (let ((divisor (divide-operands lvar l-acc)))
    (asemit a64/r2 (list op2/sdiv (rnum as-temp) (nsrc r-acc) (nsrc divisor)))
    (asemit a64/r3 (list op/madd-w (rnum t-reg) (rnum as-temp) (nsrc divisor)
			 (nsrc r-acc) 1))))

(define (generate-extend node n)
  ;; don't include template
  (generate-move (machine-num (fx- n CELL)) SCRATCH)
  (generate-slink-call slink/make-extend))
    

      
(define (generate-extra-args-cons len)
  (generate-move (machine-num (* len CELL 2)) SCRATCH)
  (generate-slink-call slink/make-extra-args))


(define (generate-extra-arg-move n)
  (generate-move (reg-offset extra-args
			     (+ (* (- n *first-stack-register*) 8) 1)) n))

;;; This stuff almost duplicates code in parassign
;;; do-trivial-lambda and indirect-lambda and do-immediate

(define (generate-extra-arg-store node arg n)
  (let ((ro (reg-offset extra-args (+ (* n 8) 1))))
    (cond ((lambda-node? arg)
	   (cond ((eq? (environment-closure (lambda-env arg)) *unit*)
		  (lambda-queue arg)
		  (generate-move (lookup node arg nil) ro))
		 (else
		  (let ((offset (environment-cic-offset (lambda-env arg))))
		    (cond ((fx= offset 0)
			   (generate-move AN ro))
			  (else                   
			   (generate-move-address (reg-offset AN offset) ro)))))))
	  ((not (addressable? (leaf-value arg)))
	   (generate-move (lookup-value node (reference-variable arg)) ro))
	  (else
	   (generate-move-addressable (leaf-value arg) ro)))))

(define (generate-two-fixnums node)
  (destructure (((then else () ref1 ref2) (call-args node)))
    (let ((reg1 (->register node (leaf-value ref1))))
      (lock reg1)
      (let ((reg2 (->register node (leaf-value ref2))))
	(unlock reg1)
        (cond ((target-fixnum? (leaf-value ref2))
	       (emit risc/and (machine-num 3) reg1 SCRATCH))
	      (else
	       (emit risc/or reg1 reg2 SCRATCH)
	       (emit risc/and (machine-num 3) SCRATCH SCRATCH)))
        (emit-compare jump-op/jn= SCRATCH zero else then)))))

(define (generate-op-with-overflow node op)
  (destructure (((then else () ref1 ref2) (call-args node)))
    (let ((reg1 (->register node (leaf-value ref1))))
      (lock reg1)
      (let ((reg2 (->register node (leaf-value ref2))))
	(lock reg2)
	(let ((target (get-register node)))
	  (unlock reg1)
	  (unlock reg2)
	  (xcase op
	    ((add)			;REG1 + REG2
	     (m-rrr op/adds-w (rnum target) (rnum reg1) (rnum reg2))
	     (emit-compare jump-op/overflow 'flags nil then else))
	    ((subtract)		;REG1 - REG2
	     (m-rrr op/subs-w (rnum target) (rnum reg1) (rnum reg2))
	     (emit-compare jump-op/overflow 'flags nil then else))
	    ((multiply)		;REG1 / 4 * REG2, in 64 bits
	     (emit risc/sra (machine-num 2) reg1 scratch)
	     (asemit a64/r3 (list op/smull (rnum as-temp) (rnum scratch)
				  (rnum reg2) 31 0))
	     (asemit a64/cmp-sxtw (list (rnum as-temp) (rnum as-temp)))
	     (m-rrr op/orr-w (rnum target) 31 (rnum as-temp))
	     (emit-compare jump-op/jn= 'flags nil then else)))
	  (mark (car (lambda-variables else)) target))))))


;;; A call to C. The arguments go in x0-x7 (doubles in d0 and d1) and on
;;; the C stack, which is SSP; T's argument registers A1, A2... are x1,
;;; x2..., so each moves down one. C clobbers x0-x18 (P to AN+1, EXTRA-ARGS,
;;; EXTRA, ASS-REG and AS-TEMP); the others survive. The result comes back
;;; in x0 (P) or d0.

(define (generate-foreign-call node)
  (destructure (((#f foreign rep-list value-rep . args) (call-args node)))
    ;; The reps come last argument first.
    (let* ((rep-list (reverse (map cadr (leaf-value rep-list))))
	   (replen (length rep-list))
	   (bump-bytes (fx* 16 (fx/ (fx+ (fx* 8 (max 0 (fx- replen 8))) 23) 16))))
      (if (fx> replen (fx+ *argument-registers* 8))
	  (bug "Can't have more than ~d arguments in foreign call"
	       (fx+ *argument-registers* 8)))
      ;; Allocate the C stack frame and save link-reg before setting
      ;; saved-ssp, so a signal frame pushed below SP never overwrites
      ;; [saved-ssp - 8].
      (emit risc/store 'l sp (reg-offset nil-reg slink/saved-sp))
      (emit risc/store 'l crit-reg (reg-offset nil-reg slink/saved-crit))
      (emit risc/sub (machine-num bump-bytes) ssp ssp)
      (emit risc/store 'l link-reg (reg-offset ssp (fx- bump-bytes 8)))
      (emit risc/add (machine-num bump-bytes) ssp as-temp)
      (emit risc/store 'l as-temp (reg-offset nil-reg slink/saved-ssp))
      (cond ((every? (lambda (x) (neq? x 'rep/double)) rep-list)
	     ;; Arguments past the eighth go on the stack, first, as 64-bit
	     ;; slots so C sees clean upper bits for pointers and longs.
	     (do ((reps (nthcdr rep-list (min replen 8)) (cdr reps))
		  (i 0 (fx+ i 8))
		  (in 9 (fx+ in 1)))
		 ((null? reps))
	       (foreign-arg-in in (lambda (from)
				    (pointer->rep from AN (car reps))))
	       (emit risc/store 'x AN (reg-offset ssp i)))
	     ;; The C function's address, through P, before P is overwritten.
	     (load-foreign-address node foreign)
	     (do ((reps rep-list (cdr reps))
		  (in A1 (fx+ in 1)))
		 ((or (null? reps) (fx> in 8)))
	       (pointer->rep in (fx- in 1) (car reps))))
	    ((or (any? (lambda (x) (neq? x 'rep/double)) rep-list)
		 (fx> (length rep-list) 2))
	     (bug "Can't deal with this mix of float reps"))
	    (else
	     (load-foreign-address node foreign)
	     (asemit a64/ldstu (list op/ldr-d 0 (rnum A1) double/low-offset))
	     (if (cdr rep-list)
		 (asemit a64/ldstu (list op/ldr-d 1 (rnum A2)
					 double/low-offset)))))
      (asemit a64/br (list op/blr (rnum an)))
      (generate-move zero extra-args)
      (generate-move zero extra)
      (do ((i a2 (fx+ i 1)))
	  ((fx> i an+1))
	(generate-move zero i))
      (emit risc/load 'l (reg-offset ssp (fx- bump-bytes 8)) link-reg)
      (case (leaf-value value-rep)
	((rep/undefined ignore)
	 (generate-move zero a1)
	 (generate-move zero p)
	 (emit risc/store 'l zero (reg-offset nil-reg slink/saved-ssp))
	 (emit risc/add (machine-num bump-bytes) ssp ssp))
	((rep/double)
	 ;; Save d0 on the C stack across slink/make-extend, which may GC,
	 ;; and leave foreign mode before calling back into T.
	 (asemit a64/ldst (list op/str-d 0 (rnum ssp) 0))
	 (generate-move zero p)
	 (generate-move zero a1)
	 (emit risc/store 'l zero (reg-offset nil-reg slink/saved-ssp))
	 (generate-move (machine-num header/double-float) AN)
	 (generate-move (machine-num 8) scratch)
	 (generate-slink-call slink/make-extend)
	 (asemit a64/ldst (list op/ldr-d 0 (rnum ssp) 0))
	 (asemit a64/ldstu (list op/str-d 0 (rnum AN) double/low-offset))
	 (generate-move AN A1)
	 (emit risc/add (machine-num bump-bytes) ssp ssp))
	(else
	 (rep->pointer P A1 (leaf-value value-rep))
	 (generate-move zero p)
	 (emit risc/store 'l zero (reg-offset nil-reg slink/saved-ssp))
	 (emit risc/add (machine-num bump-bytes) ssp ssp))))))

;;; Load the address of the C function that FOREIGN names into AN.
(define (load-foreign-address node foreign)
  (generate-move (lookup-value node (leaf-value foreign)) an)
  (emit risc/load 'l (reg-offset an 6) an))

;;; Call PROC with the register that holds foreign argument IN (A1 is the
;;; first): an argument register, or else a slot in EXTRA-ARGS.
(define (foreign-arg-in in proc)
  (cond ((fx< in AN) (proc in))
	(else
	 (emit risc/load 'l
	       (reg-offset extra-args (+ (* (- in AN) 8) %%car))
	       parassign-extra)
	 (proc parassign-extra))))

(define (pointer->rep from to rep)
  (case rep
    ((rep/pointer) (generate-move from to))
    ((rep/extend) (emit risc/add (machine-num 2) from to))
    ((rep/c-pointer) 
     (emit risc/add (machine-num 2) from to)
     (emit risc/srl (machine-num 2) to to) 
     (emit risc/sll (machine-num 2) to to))
    ((rep/string)
     (emit risc/load 'l (reg-offset from 2) vector)
     (emit risc/load 'l (reg-offset from 6) scratch)
     (emit risc/add scratch vector vector)
     (emit risc/add (machine-num 2) vector to))
    ((rep/char)
     (emit risc/srl (machine-num 8) from to))
    (else
     (asemit a64/bitfield (list op/sbfm-x (rnum to) (nsrc from) 2 31)))))

(define (rep->pointer from to rep)
  (case rep
    ((rep/pointer) (generate-move from to))
    ((rep/extend) (emit risc/sub (machine-num 2) from to))
    ((rep/char)
     (emit risc/sll (machine-num 8) from to)
     (emit risc/or (machine-num header/char) to to))
    (else
     (emit risc/sll (machine-num 2) from to))))
     
