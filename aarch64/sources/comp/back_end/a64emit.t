(herald a64emit)

;;; Emitting instructions, from mipsemit.t.
;;;
;;; The code generator, the shared RISC code generator (riscgen.t and the
;;; others) and LAP emit the RISC instructions risc/add, risc/sub,
;;; risc/and, risc/or, risc/xor, risc/sll, risc/srl, risc/sra, risc/load
;;; and risc/store, with MIPS's operands: registers, ZERO, literals of any
;;; size, and memory at any offset from a register. Here they are macros
;;; that emit the AArch64 instructions for those operands, using AS-TEMP
;;; (x17) when an operand does not fit.
;;;
;;; T values are 32 bits. Arithmetic uses the 32-bit (W) instructions,
;;; which clear the upper half of the 64-bit register, so a register holds
;;; a T value zero extended; a pointer to memory below 4 GB is an address.

(define (emit op . args)
  (let ((args (map! ->field-group args)))
    (if (not (expand-instruction op args))
	(asemit op args))))

;;; Emit the instruction OP with ARGS, if it is a macro, and return true.
(define-operation (expand-instruction op args)
  (ignore op args)
  nil)

(define-local-syntax (define-macro-instruction name args . body)
  `(define ,name
     (object nil
       ((expand-instruction self l)
	(apply (lambda ,args ,@body) l)
	t)
       ((identification self) ',name))))

(define (->field-group operand)
  (xcond ((fixnum? operand)
	  (register->field-group operand))
         ((atom? operand) operand)
         ((fixnum? (car operand))
	  (list 'reg-offset (car operand) (cdr operand)))
	 ((atom? (car operand)) operand)))

(define (register->field-group reg)
  (cond ((fx< reg *real-registers*) reg)
	(else
	 (list 'reg-offset SP (fx* CELL (fx- reg *real-registers*))))))

;;; Machine instructions. R... are registers of the code generator; N...
;;; machine register numbers.

(define (m-rrr op nd nn nm . shift)
  (asemit a64/rrr (list op nd nn nm
			(if shift (car shift) 0)
			(if shift (cadr shift) 0))))

(define (m-rri op nd nn imm sh)
  (asemit a64/rri (list op nd nn imm sh)))

(define (lit? x)
  (and (pair? x) (memq? (car x) '(lit unsigned))))

(define (label-literal? x)
  (and (pair? x) (memq? (car x) '(handler-diff label-offset))))

(define (lit-value x) (cdr x))

;;; The machine number of register R as a source of a shifted register or
;;; logical instruction, where 31 is the zero register: SSP is copied to
;;; SSP-TEMP first, leaving AS-TEMP free for constants and offsets.
(define (src-register r)
  (cond ((eq? r ssp)
	 (m-rri op/addi-x (rnum ssp-temp) 31 0 0)
	 ssp-temp)
	((fixnum? r) r)
	(else (bug "not a register ~s" r))))

(define-integrable (nsrc r) (rnum (src-register r)))

(define (emit-move-register from to)
  (cond ((or (eq? to zero) (eq? from to)))
	((eq? to ssp)
	 (m-rri op/addi-x 31 (nsrc from) 0 0))
	((eq? from ssp)
	 (m-rri op/addi-x (rnum to) 31 0 0))
	(else
	 (m-rrr op/orr-w (rnum to) 31 (rnum from)))))

;;; Load the 32-bit value whose halves are HI and LO into register R.
(define (emit-load-halves hi lo r)
  (cond ((eq? r zero))
	((eq? r ssp)
	 (emit-load-halves hi lo as-temp)
	 (emit-move-register as-temp ssp))
	(else
	 (let ((n (rnum r)))
	   (cond ((fx= hi 0)
		  (asemit a64/movw (list op/movz-w n lo 0)))
		 ((fx= hi #xffff)
		  (asemit a64/movw (list op/movn-w n (fixnum-logand #xffff
								   (fixnum-lognot lo))
					 0)))
		 ((fx= lo 0)
		  (asemit a64/movw (list op/movz-w n hi 1)))
		 (else
		  (asemit a64/movw (list op/movz-w n lo 0))
		  (asemit a64/movw (list op/movk-w n hi 1))))))))

(define (emit-load-constant value r)
  (emit-load-halves (fixnum-logand #xffff (fixnum-ashr value 16))
		    (fixnum-logand #xffff value)
		    r))

;;; R2 + VALUE into D.
(define (emit-add-immediate value r2 d)
  (cond ((eq? d zero))
	((eq? r2 zero)
	 (emit-load-constant value d))
	((fx= value 0)
	 (emit-move-register r2 d))
	((or (eq? r2 ssp) (eq? d ssp))
	 (let ((op (if (fx< value 0) op/subi-x op/addi-x))
	       (a (if (fx< value 0) (fx- 0 value) value)))
	   (cond ((fx<= a #xfff)
		  (m-rri op (rnum d) (rnum r2) a 0))
		 ((and (fx= (fixnum-logand a #xfff) 0) (fx<= a #xfff000))
		  (m-rri op (rnum d) (rnum r2) (fixnum-ashr a 12) 1))
		 (else
		  (emit-load-constant value as-temp)
		  (m-rrr op/add-w (rnum as-temp) (nsrc r2) (rnum as-temp))
		  (emit-move-register as-temp d)))))
	(else
	 (let ((op (if (fx< value 0) op/subi-w op/addi-w))
	       (a (if (fx< value 0) (fx- 0 value) value)))
	   (cond ((fx<= a #xfff)
		  (m-rri op (rnum d) (rnum r2) a 0))
		 ((and (fx= (fixnum-logand a #xfff) 0) (fx<= a #xfff000))
		  (m-rri op (rnum d) (rnum r2) (fixnum-ashr a 12) 1))
		 (else
		  (emit-load-constant value as-temp)
		  (m-rrr op/add-w (rnum d) (rnum r2) (rnum as-temp))))))))

;;; D = S2 + S1.
(define-macro-instruction risc/add (s1 s2 d)
  (cond ((eq? d zero))
	((label-literal? s1)
	 (let ((n2 (cond ((eq? s2 zero)
			  (emit-move-register zero ssp-temp)
			  (rnum ssp-temp))
			 (else (rnum s2))))
	       (nd (if (eq? d ssp) (rnum as-temp) (rnum d))))
	   (asemit a64/label-add (list 0 nd n2 s1))
	   (asemit a64/label-add (list 1 nd n2 s1))
	   (if (eq? d ssp) (emit-move-register as-temp ssp))))
	((lit? s1)
	 (emit-add-immediate (lit-value s1) s2 d))
	((eq? s1 zero) (emit-move-register s2 d))
	((eq? s2 zero) (emit-move-register s1 d))
	((eq? d ssp)
	 (m-rrr op/add-w (rnum as-temp) (nsrc s2) (nsrc s1))
	 (emit-move-register as-temp ssp))
	(else
	 (m-rrr op/add-w (rnum d) (nsrc s2) (nsrc s1)))))

;;; D = S2 - S1.
(define-macro-instruction risc/sub (s1 s2 d)
  (cond ((eq? d zero))
	((lit? s1)
	 (emit-add-immediate (fx- 0 (lit-value s1)) s2 d))
	((eq? s1 zero) (emit-move-register s2 d))
	((eq? d ssp)
	 (m-rrr op/sub-w (rnum as-temp) (nsrc s2) (nsrc s1))
	 (emit-move-register as-temp ssp))
	(else
	 (m-rrr op/sub-w (rnum d) (nsrc s2) (nsrc s1)))))

(define (emit-logical op opi s1 s2 d)
  (cond ((eq? d zero))
	((eq? d ssp)
	 (emit-logical op opi s1 s2 as-temp)
	 (emit-move-register as-temp ssp))
	((lit? s1)
	 (let ((value (lit-value s1)))
	   (cond ((fx= value 0)
		  (if (fx= op op/and-w)
		      (emit-move-register zero d)
		      (emit-move-register s2 d)))
		 ((eq? s2 zero)
		  (if (fx= op op/and-w)
		      (emit-move-register zero d)
		      (emit-load-constant value d)))
		 ((logical-immediate value)
		  => (lambda (e)
		       (asemit a64/bitfield
			       (list opi (rnum d) (nsrc s2) (car e) (cdr e)))))
		 (else
		  (emit-load-constant value as-temp)
		  (m-rrr op (rnum d) (nsrc s2) (rnum as-temp))))))
	(else
	 (m-rrr op (rnum d) (nsrc s2) (nsrc s1)))))

(define-macro-instruction risc/and (s1 s2 d)
  (emit-logical op/and-w op/andi-w s1 s2 d))
(define-macro-instruction risc/or (s1 s2 d)
  (emit-logical op/orr-w op/orri-w s1 s2 d))
(define-macro-instruction risc/xor (s1 s2 d)
  (emit-logical op/eor-w op/eori-w s1 s2 d))

;;; D = S2 shifted by S1.
(define (emit-shift kind s1 s2 d)
  (cond ((eq? d zero))
	((eq? d ssp)
	 (emit-shift kind s1 s2 as-temp)
	 (emit-move-register as-temp ssp))
	((eq? s2 zero) (emit-move-register zero d))
	((lit? s1)
	 (let ((n (fixnum-logand (lit-value s1) 31))
	       (nd (rnum d))
	       (n2 (nsrc s2)))
	   (cond ((fx= n 0) (emit-move-register s2 d))
		 (else
		  (xcase kind
		    ((sll) (asemit a64/bitfield
				   (list op/ubfm-w nd n2 (fx- 32 n) (fx- 31 n))))
		    ((srl) (asemit a64/bitfield (list op/ubfm-w nd n2 n 31)))
		    ((sra) (asemit a64/bitfield (list op/sbfm-w nd n2 n 31))))))))
	((eq? s1 zero) (emit-move-register s2 d))
	(else
	 (asemit a64/r2 (list (xcase kind
				((sll) op2/lslv)
				((srl) op2/lsrv)
				((sra) op2/asrv))
			      (rnum d) (nsrc s2) (nsrc s1))))))

(define-macro-instruction risc/sll (s1 s2 d) (emit-shift 'sll s1 s2 d))
(define-macro-instruction risc/srl (s1 s2 d) (emit-shift 'srl s1 s2 d))
(define-macro-instruction risc/sra (s1 s2 d) (emit-shift 'sra s1 s2 d))

;;; Memory: OP is the scaled opcode for an access of SCALE bytes, at
;;; (reg-offset base offset).
(define (emit-memory op scale nt ro)
  (destructure (((#f base offset) ro))
    (cond ((eq? base zero)
	   (emit-load-constant offset as-temp)
	   (asemit a64/ldst (list op nt (rnum as-temp) 0)))
	  (else
	   (let ((nb (rnum base)))
	     (cond ((and (fx>= offset -256) (fx<= offset 255)
			 (or (fx< offset 0)
			     (fxn= 0 (fixnum-logand offset (fx- scale 1)))))
		    (asemit a64/ldstu (list op nt nb offset)))
		   ((and (fx>= offset 0)
			 (fx= 0 (fixnum-logand offset (fx- scale 1)))
			 (fx< (fx/ offset scale) 4096))
		    (asemit a64/ldst (list op nt nb (fx/ offset scale))))
		   (else
		    (emit-load-constant offset as-temp)
		    (asemit a64/ldstr (list op nt nb (rnum as-temp))))))))))

(define-macro-instruction risc/load (size ro d)
  (receive (op scale)
	   (xcase size
	     ((x) (return op/ldr-x 8))
	     ((l) (return op/ldr-w 4))
	     ((uw) (return op/ldrh 2))
	     ((sw) (return op/ldrsh-w 2))
	     ((ub) (return op/ldrb 1))
	     ((sb) (return op/ldrsb-w 1)))
    (cond ((eq? d ssp)
	   (emit-memory op scale (rnum as-temp) ro)
	   (emit-move-register as-temp ssp))
	  (else
	   (emit-memory op scale (rnum d) ro)))))

(define-macro-instruction risc/store (size r ro)
  (receive (op scale)
	   (xcase size
	     ((x) (return op/str-x 8))
	     ((l) (return op/str-w 4))
	     ((w) (return op/strh 2))
	     ((b) (return op/strb 1)))
    (let ((nt (nsrc r)))
      (emit-memory op scale nt ro))))

;;; Set the condition flags for REG1 - REG2 (CMP).
(define (emit-cmp reg1 reg2)
  (let ((n1 (cond ((lit? reg1)
		   (emit-load-constant (lit-value reg1) as-temp)
		   (rnum as-temp))
		  (else (nsrc reg1)))))
    (cond ((lit? reg2)
	   (let ((v (lit-value reg2)))
	     (cond ((and (fx>= v 0) (fx<= v #xfff))
		    (m-rri op/subsi-w 31 n1 v 0))
		   ((and (fx< v 0) (fx>= v #x-fff))
		    (m-rri op/addsi-w 31 n1 (fx- 0 v) 0))
		   ((fx= n1 (rnum as-temp))
		    (bug "two literals in a compare ~s ~s" reg1 reg2))
		   (else
		    (emit-load-constant v as-temp)
		    (m-rrr op/subs-w 31 n1 (rnum as-temp))))))
	  (else
	   (m-rrr op/subs-w 31 n1 (nsrc reg2))))))

;;; ADR R, OFFSET bytes from here, where OFFSET is a fixnum or a mutable
;;; cell (see code-offset).
(define (emit-adr r offset)
  (asemit a64/adr (list (rnum r) offset)))

(define (emit-br r)
  (asemit a64/br (list op/br (nsrc r))))

;;; Moves, from mipsemit.t.

(define (generate-move ref1 ref2)
  (if (neq? ref1 ref2)
      (cond ((and (pair? ref1) (null? (cdr ref1)))
	     (generate-move-address (car ref1) ref2))
	    ((register? ref2)
	     (cond ((register? ref1)
		    (emit risc/add ref1 zero ref2))
		   ((and (pair? ref1)
			 (eq? (car ref1) 'lit))
		    (emit-load-constant (cdr ref1) ref2))
		   (else
		    (emit risc/load 'l ref1 ref2))))
	    ((register? ref1)
	     (emit risc/store 'l ref1 ref2))
	    (else
	     (if (and (pair? ref1) (eq? (car ref1) 'lit))
		 (emit-load-constant (cdr ref1) extra)
		 (emit risc/load 'l ref1 extra))
	     (emit risc/store 'l extra ref2)))))

(define (generate-move-addressable x mreg)
  (if (eq? x 0) (generate-move zero mreg)
  (let ((reg (if (register? mreg) mreg extra)))
  (xcond ((eq? x '#t)
	  (emit risc/add (machine-true-value) zero reg))
         ((eq? x '#f)
	  (emit risc/add nil-reg zero reg))
	 ((fixnum? x)
	  ;; X * 4, which may not be a host fixnum.
	  (emit-load-halves (fixnum-logand #xffff (fixnum-ashr x 14))
			    (fixnum-logand #xffff (fixnum-ashl x 2))
			    reg))
	((char? x)
	 (emit-load-constant (fx+ (fixnum-ashl (char->ascii x) 8) header/char)
			     reg)))
  (generate-move reg mreg))))

(define (move-small-number x reg)
  (emit-load-constant x reg))

(define (emit-noop)
  (asemit a64/nop '()))

(define (generate-move-address from to)
  (cond ((register? to)
         (if (or (atom? from)
                 (neq? (car from) to)
                 (neq? (cdr from) 0))
             (emit risc/add (machine-num (cdr from)) (car from) to)))
        (else
	 (emit risc/add (machine-num (cdr from)) (car from) extra)
         (emit risc/store 'l extra to))))

(define (need-stack-frame)
  (modify (lambda-max-temps *lambda*)
	  (lambda (max-temp)
	    (max 1 max-temp))))

;;; Jump through the table of branches that follows, each two instructions,
;;; to entry REG / 4 (computed goto).
(define (emit-goto reg)
  (need-stack-frame)
  (emit-adr link-reg 12)
  (m-rrr op/add-w (rnum scratch) (rnum link-reg) (nsrc reg) 0 1)
  (emit-br scratch))

;;; The descriptor of the template of FROM, into TO.
(define (generate-move-pcrel from to)
  (cond ((register? to)
	 (emit-adr to (tp-offset from)))
	(else
	 (emit-adr extra (tp-offset from))
	 (emit risc/store 'l extra to))))

;;; Calls. A call sets the link register to the code after the template
;;; that follows the branch: 20 bytes past the ADR before the branch.

(define-integrable (generate-slink-call offset)
  (need-stack-frame)
  (emit risc/load 'l (reg-offset nil-reg offset) extra)
  (emit-adr link-reg 20)
  (emit-br extra)
  (emit-bogus-stack-template))

(define-integrable (generate-slink-jump offset)
  (emit risc/load 'l (reg-offset nil-reg offset) extra)
  (emit-br extra))

(define-integrable (generate-jump label)
  (emit-jump label))

(define-integrable (generate-avoid-jump label)
  (emit-avoid-jump label))

(define-integrable (generate-save-jump-and-link l)
  (emit-branch-and-link l 12))

(define-integrable (generate-save-avoid-jump-and-link l)
  (emit-branch-and-link l 12))

(define (generate-general-call-and-link proc-var n-args)
  (cond ((and (or (variable-binder proc-var)
		  (var-is-vcell? proc-var)))
	 (emit risc/load 'l (reg-offset nil-reg slink/icall) extra))
	(else
         (emit risc/load 'l (reg-offset P (fx- tag/extend CELL)) extra)
	 (emit risc/add (machine-num 2) extra extra)))
  (generate-move (machine-num (fx+ n-args 1)) NARGS)
  (emit-adr link-reg 20)
  (emit-br extra))

(define (generate-general-call proc-var n-args)
  (cond ((and (or (variable-binder proc-var)
		  (var-is-vcell? proc-var)))
	 (emit risc/load 'l (reg-offset nil-reg slink/icall) extra))
	(else
         (emit risc/load 'l (reg-offset P (fx- tag/extend CELL)) extra)
	 (emit risc/add (machine-num 2) extra extra)))
  (generate-move (machine-num (fx+ n-args 1)) NARGS)
  (emit-br extra))

(define (generate-return n-args)
  (generate-move (machine-num (fx- -1 n-args)) NARGS)
  (emit-br link-reg))
