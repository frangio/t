(herald a64lap)

;;; LAP, the assembly language of T's kernel, from mipslap.t.
;;;
;;; LAP code shared with MIPS and SPARC (risckernel.t and the others) is
;;; written for branches with delay slots: the instruction after JR, JALR
;;; or JL runs before the branch takes effect, and JALR and JL set the link
;;; register to the address after that instruction. LAP-TRANSDUCE here
;;; emits that instruction first and then the branch, and for JALR and JL
;;; an ADR before both that sets the link register to the address after
;;; the branch, so the delay slot instruction sees the link register as it
;;; would on MIPS.

(define lap-pseudo-ops (make-table 'lap-pseudo-ops))
(define lap-instructions (make-table 'lap-instruction))

(define-local-syntax (define-lap-syntax pattern . body)
  `(set (table-entry lap-pseudo-ops ',(car pattern))
	(object (lambda ,(cdr pattern) ,@body)
	  ((identification self) ',(car pattern)))))

(define-local-syntax (define-j-syntax j)
  `(define-lap-syntax (,j arg1 arg2 label)
     (*jlap ,(concatenate-symbol 'jump-op/ j) arg1 arg2 label)))

(define-local-syntax (define-arith-syntax op)
  `(define-lap-syntax (,op arg1 arg2 . arg3)
     (*arithlap ,(concatenate-symbol 'risc/ op) arg1 arg2
		(if arg3 (car arg3) arg2))))

(define-j-syntax j=)
(define-j-syntax jn=)
(define-j-syntax j<)
(define-j-syntax j<=)
(define-j-syntax j>)
(define-j-syntax j>=)
(define-j-syntax uj<)
(define-j-syntax uj>)
(define-j-syntax uj<=)
(define-j-syntax uj>=)

(define-lap-syntax (jbr lab)
  (emit-jump lab))

(define (*jlap jop arg1 arg2 label)
  (let ((next (cons label nil)))
    (emit-compare jop (lap-eval arg1) (lap-eval arg2) label next)
    (emit-tag next)))

(define (*arithlap inst arg1 arg2 arg3)
  (emit inst (lap-eval arg1) (lap-eval arg2) (lap-eval arg3)))

(define-lap-syntax (move a b)
  (emit risc/add (lap-eval a) zero (lap-eval b)))

(import t-implementation-env bignum?)

(define-lap-syntax (movec a b)
  (let ((num (eval a orbit-env))
	(tar (lap-eval b)))
    (if (bignum? num)
	(emit-load-halves (bignum-bit-field num 16 16)
			  (bignum-bit-field num 0 16)
			  tar)
	(emit-load-constant num tar))))

(define-lap-syntax (template pointer nargs nary?)
  (asemit stemplate1 '(()))
  (asemit template2 '())
  (asemit laptemplate3 (list pointer nargs nary?)))

(define-lap-syntax (movea lab reg)
  (emit-adr (lap-eval reg) (cons 'label (maybe-cons-an-ib lab))))

(define-lap-syntax (clear size mem)
  (emit risc/store size zero (lap-eval mem)))

(define-lap-syntax (store size reg mem)
    (emit risc/store size (lap-eval reg) (lap-eval mem)))

(define-lap-syntax (load size mem reg)
    (emit risc/load size (lap-eval mem) (lap-eval reg)))

(define-arith-syntax add)
(define-arith-syntax sub)
(define-arith-syntax or)
(define-arith-syntax and)
(define-arith-syntax xor)
(define-arith-syntax sra)
(define-arith-syntax srl)
(define-arith-syntax sll)

(set (table-entry lap-pseudo-ops 'mask)
     (table-entry lap-pseudo-ops 'and))

(define %%car 1)
(define %%cdr -3)

;;; Branches with a delay slot: (JR reg), (JALR reg) and (JL label).

(define-structure-type delayed
  kind		; jr, jalr or jl
  target	; the register or label
  adr-offset	; for jalr and jl: the ADR's offset cell
  mark)		; ... and the length of the block's instructions after it

(let ((m (stype-master delayed-stype)))
  (set (delayed-adr-offset m) nil)
  (set (delayed-mark m) nil))

(define (lap-last-operand inst)
  (if (null? (cdr inst)) (car inst) (lap-last-operand (cdr inst))))

(define (lap-delayed-branch inst)
  (and (pair? inst)
       (memq? (car inst) '(jr jalr jl))
       (let ((d (make-delayed)))
	 (set (delayed-kind d) (car inst))
	 (set (delayed-target d)
	      (if (eq? (car inst) 'jl) (cadr inst) (lap-eval (cadr inst))))
	 ;; JALR through the link register jumps to its old value.
	 (if (and (eq? (car inst) 'jalr) (eq? (delayed-target d) link-reg))
	     (block (emit risc/add link-reg zero branch-temp)
		    (set (delayed-target d) branch-temp)))
	 (cond ((neq? (car inst) 'jr)
		(let ((cell (list 0)))
		  (emit-adr link-reg cell)
		  (set (delayed-adr-offset d) cell)
		  (set (delayed-mark d)
		       (length (ib-instructions *current-ib*))))))
	 d)))

;;; Before the delay slot instruction INST: if it sets the register that a
;;; JR or JALR jumps through, jump through a copy.
(define (lap-delay-slot d inst)
  (if (and (neq? (delayed-kind d) 'jl)
	   (memq? (car inst) '(move movec load add sub or and xor sra srl sll
			       mask movea))
	   (eq? (lap-eval (lap-last-operand inst)) (delayed-target d)))
      (block (emit risc/add (delayed-target d) zero branch-temp)
	     (set (delayed-target d) branch-temp))))

(define (lap-finish-delayed d)
  (cond ((delayed-adr-offset d)
	 => (lambda (cell)
	      (set (car cell)
		   (fx* 4 (fx+ 2 (fx- (length (ib-instructions *current-ib*))
				      (delayed-mark d))))))))
  (xcase (delayed-kind d)
    ((jr jalr) (emit-br (delayed-target d)))
    ((jl) (emit-branch-to (delayed-target d)))))

(define (lap-transduce is)
  (iterate loop ((is is) (pending nil))
    (cond ((null? is)
	   (if pending (lap-finish-delayed pending)))
	  ((lap-delayed-branch (car is))
	   => (lambda (d)
		(if pending (bug "LAP branch ~s in a delay slot" (car is)))
		(loop (cdr is) d)))
	  (pending
	   (let ((inst (car is)))
	     (if (atom? inst) (bug "LAP label ~s in a delay slot" inst))
	     (cond ((neq? (car inst) 'noop)	; an empty delay slot
		    (lap-delay-slot pending inst)
		    (lap-transduce-1 inst)))
	     (lap-finish-delayed pending)
	     (loop (cdr is) nil)))
	  (else
	   (lap-transduce-1 (car is))
	   (loop (cdr is) nil)))))

(define (lap-transduce-1 inst)
  (cond ((atom? inst)
	 (or (ib-cc *current-ib*) (emit-jump inst))
	 (emit-tag inst))
	((eq? (car inst) 'noop) (emit-noop))	; such as a label's only code
	((table-entry lap-pseudo-ops (car inst))
	 => (lambda (proc) (apply proc (cdr inst))))
	((table-entry lap-instructions (car inst))
	 => (lambda (proc)
	      (apply emit proc (map! lap-eval (cdr inst)))))
	(else (error "Bad lap ~s" inst))))
