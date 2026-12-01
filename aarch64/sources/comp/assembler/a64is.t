(herald a64is)

;;; AArch64 instruction encodings, and the little-endian templates, which
;;; are those of the pmax (le_mipsis.t).
;;;
;;; Every instruction here is one 32-bit word, written at byte I of the
;;; code vector BV. Its operands are machine register numbers and
;;; immediates that already fit their fields: risc/add and the other
;;; instructions the code generator emits are macros (a64emit.t) that
;;; choose these encodings. A host fixnum has 30 bits, so a word is built
;;; as two 16-bit halves.

(define *offset-from-template* 10)

(define (set-word bv i hi lo)
  (set (bref bv i) (fixnum-logand #xff lo))
  (set (bref bv (fx+ i 1)) (fixnum-logand #xff (fixnum-ashr lo 8)))
  (set (bref bv (fx+ i 2)) (fixnum-logand #xff hi))
  (set (bref bv (fx+ i 3)) (fixnum-logand #xff (fixnum-ashr hi 8))))

(define (set-16 bv i val)
  (set (bref bv i) (fixnum-logand #xff val))
  (set (bref bv (fx+ i 1)) (fixnum-logand #xff (fixnum-ashr val 8))))

(define (set-24 bv i val)
  (set (bref bv i) (fixnum-logand #xff val))
  (set (bref bv (fx+ i 1)) (fixnum-logand #xff (fixnum-ashr val 8)))
  (set (bref bv (fx+ i 2)) (fixnum-logand #xff (fixnum-ashr val 16))))

;;; Templates, as on the pmax:
;|handler offset   | annotation offsetSHI|
;|           code vector offset          |
;| pointer         | nargs | ?template |

(define (template1 bv i l h)
  (set-16 bv (fx+ i 2)
       (if h
	   (field-check "handler offset"
			(fx- (address-of h) (fx+ i 10)) ;this template is at i+10
			#x-8000 #x7fff)
	   0))
  (set-16 bv i
       (get-template-annotation l)))

;;; LAP's TEMPLATE has no node, and passes no L.
(define (template2 bv i . l)
  (cond ((and l (table-entry *template-descriptors* (car l)))
	 => (lambda (pair)
	      (set (car pair) (fixnum-ashr (fx+ i 8) 2))))) ;longwords
  (set-24 bv i (fx+ i 8))
  (set (bref bv (fx+ i 3)) 0))

(define (template3 bv i l)
  (set-16 bv (fx+ i 2) (get-template-cells l))
  (set (bref-8-u bv (fx+ i 1)) (get-template-nargs l))
  (set (bref-8-u bv i)
       (if (template-nary l) (fx+ header/template 128) header/template)))

(define (stemplate1 bv i l)
  (set-16 bv (fx+ i 2) 0)	;handler offset
  (set-16 bv i
       (if (not l) 0 (get-template-annotation l))))

(define (stemplate3 bv i l encloser)
  (set-16 bv (fx+ i 2)
       (let ((n (lambda-max-temps encloser)))
	 (if (fx= n 1) 0 (fx+ (fx- n *real-registers*) 1))))
  (set (bref-8-u bv (fx+ i 1)) (if (not l) -2 (get-template-nargs l)))
  (set (bref-8-u bv i)
       (if (and l (template-nary l))
	   (fx+ header/template 128) header/template)))

(define (laptemplate3 bv i pointer nargs nary?)
  (set-16 bv (fx+ i 2) pointer)
  (set (bref-8-u bv (fx+ i 1)) nargs)
  (set (bref-8-u bv i)
       (if nary? (fx+ header/template 128) header/template)))

(define (write-i-bytes bv i)
  (let ((write-byte
	 (lambda (byte)
	   (writec (terminal-output) (digit->char (fx-ashr byte 4) 16))
	   (writec (terminal-output) (digit->char (fx-and byte 15) 16)))))
    (write-byte (bref-8-u bv (fx+ i 3)))
    (write-byte (bref-8-u bv (fx+ i 2)))
    (write-byte (bref-8-u bv (fx+ i 1)))
    (write-byte (bref-8-u bv i))))

;;; Registers. The code generator's registers are P, A1 to AN+1 (0 to 13),
;;; which are x0 to x13, and the special registers below, numbered from -1
;;; down. SSP, the C stack pointer, is SP, which shares number 31 with
;;; ZERO; the macros in a64emit.t tell them apart. AS-TEMP, x17, belongs to
;;; those macros.
;;;
;;; x0-x15 are the C convention's argument and temporary registers, which
;;; a foreign call clobbers; the special registers that must survive one
;;; are in x19-x25, which C preserves.

;;; BRANCH-TEMP, x26, holds the target of a LAP branch whose delay slot
;;; instruction overwrites it (a64lap.t). SSP-TEMP, x27, holds SSP when an
;;; instruction reads it in a field where 31 is the zero register.
(define as-temp -14)
(define branch-temp -15)
(define ssp-temp -16)

(define (rnum r)
  (cond ((fx>= r 0) r)
	(else
	 (vref '#(nil 31 14 15 19 20 21 22 23 25 30 16 24 31 17 26 27) (- r)))))

(define *reg-names* (make-vector *real-registers*))
(set (vref *reg-names* 0) "p")
(do ((i 1 (fx+ i 1)))
    ((fx= i AN)
     (set (vref *reg-names* AN) "an")
     (set (vref *reg-names* AN+1) "an+1"))
  (set (vref *reg-names* i)
       (format nil "a~d" i)))

(define (rname r)
  (cond ((fx>= r 0)
	 (vref *reg-names* r))
	(else
	 (vref '#("nil" "zero" "eargs" "extra" "scratch" "nil" "pex" "vector"
			"t" "sp" "link" "ass" "crit" "ssp" "x17" "x26" "x27")
	       (- r)))))

(define (xname n)
  (if (fx= n 31) "zr/sp" (format nil "x~d" n)))

;;; Opcodes are the high 16 bits of an instruction word, with the fields
;;; that are in those bits clear.

;; Add, subtract and logical, shifted register: Rd, Rn, Rm, shift, amount.
(define-constant op/add-w  #x0B00)
(define-constant op/adds-w #x2B00)
(define-constant op/sub-w  #x4B00)
(define-constant op/subs-w #x6B00)
(define-constant op/and-w  #x0A00)
(define-constant op/orr-w  #x2A00)
(define-constant op/eor-w  #x4A00)
(define-constant op/ands-w #x6A00)

;; Add and subtract, immediate: Rd, Rn, imm12, shift by 12?
(define-constant op/addi-w  #x1100)
(define-constant op/addsi-w #x3100)
(define-constant op/subi-w  #x5100)
(define-constant op/subsi-w #x7100)
(define-constant op/addi-x  #x9100)
(define-constant op/subi-x  #xD100)

;; Logical immediate and bitfield moves: Rd, Rn, immr, imms.
(define-constant op/andi-w #x1200)
(define-constant op/orri-w #x3200)
(define-constant op/eori-w #x5200)
(define-constant op/sbfm-w #x1300)
(define-constant op/ubfm-w #x5300)
(define-constant op/sbfm-x #x9340)

;; Two sources: the low 16 bits' opcode.
(define-constant op2/lslv #x2000)
(define-constant op2/lsrv #x2400)
(define-constant op2/asrv #x2800)
(define-constant op2/sdiv #x0C00)

;; Three sources.
(define-constant op/madd-w #x1B00)
(define-constant op/smull  #x9B20)

;; Loads and stores, scaled unsigned offset.
(define-constant op/ldr-w   #xB940)
(define-constant op/str-w   #xB900)
(define-constant op/ldr-x   #xF940)
(define-constant op/str-x   #xF900)
(define-constant op/ldrh    #x7940)
(define-constant op/strh    #x7900)
(define-constant op/ldrb    #x3940)
(define-constant op/strb    #x3900)
(define-constant op/ldrsh-w #x79C0)
(define-constant op/ldrsb-w #x39C0)
(define-constant op/ldr-d   #xFD40)
(define-constant op/str-d   #xFD00)

;;; The unscaled (signed 9-bit offset) and register offset forms of each
;;; of those are its opcode less #x100, and less #xE0.
(define-integrable (unscaled-op op) (fx- op #x100))
(define-integrable (register-op op) (fx- op #xE0))

(define-constant op/movn-w #x1280)
(define-constant op/movz-w #x5280)
(define-constant op/movk-w #x7280)

(define-constant op/br  #xD61F)
(define-constant op/blr #xD63F)

(define (field-check name val lo hi)
  (if (or (fx< val lo) (fx> val hi))
      (bug "AArch64 ~a field out of range: ~d" name val)
      val))

(define (op-name op)
  (cond ((assq op '((#x0B00 . "add") (#x2B00 . "adds") (#x4B00 . "sub")
		    (#x6B00 . "subs") (#x0A00 . "and") (#x2A00 . "orr")
		    (#x4A00 . "eor") (#x6A00 . "ands") (#x1100 . "add")
		    (#x3100 . "adds") (#x5100 . "sub") (#x7100 . "subs")
		    (#x9100 . "add.x") (#xD100 . "sub.x") (#x1200 . "and")
		    (#x3200 . "orr") (#x5200 . "eor") (#x1300 . "sbfm")
		    (#x5300 . "ubfm") (#x9340 . "sbfm.x")
		    (#xB940 . "ldr") (#xB900 . "str")
		    (#xF940 . "ldr.x") (#xF900 . "str.x")
		    (#x7940 . "ldrh") (#x7900 . "strh") (#x3940 . "ldrb")
		    (#x3900 . "strb") (#x79C0 . "ldrsh") (#x39C0 . "ldrsb")
		    (#xFD40 . "ldr.d") (#xFD00 . "str.d") (#x1280 . "movn")
		    (#x5280 . "movz") (#x7280 . "movk") (#xD61F . "br")
		    (#xD63F . "blr") (#x1B00 . "madd") (#x9B20 . "smull")))
	 => cdr)
	(else (format nil "op~x" op))))

(define a64/rrr
  (object (lambda (bv i op rd rn rm shift amount)
	    (set-word bv i
		      (fx-ior op (fx-ior (fixnum-ashl shift 6) rm))
		      (fx-ior (fixnum-ashl (field-check "shift" amount 0 31) 10)
			      (fx-ior (fixnum-ashl rn 5) rd))))
    ((instruction-as-string self i op rd rn rm shift amount)
     (format nil "~a ~a,~a,~a~a" (op-name op) (xname rd) (xname rn)
	     (xname rm)
	     (if (fx= amount 0) "" (format nil ",~a ~d"
					   (vref '#("lsl" "lsr" "asr") shift)
					   amount))))
    ((identification self) "rrr")))

(define a64/rri
  (object (lambda (bv i op rd rn imm sh)
	    (field-check "imm12" imm 0 4095)
	    (set-word bv i
		      (fx-ior op (fx-ior (fixnum-ashl sh 6) (fixnum-ashr imm 6)))
		      (fx-ior (fixnum-ashl (fixnum-logand imm 63) 10)
			      (fx-ior (fixnum-ashl rn 5) rd))))
    ((instruction-as-string self i op rd rn imm sh)
     (format nil "~a ~a,~a,#~d~a" (op-name op) (xname rd) (xname rn) imm
	     (if (fx= sh 0) "" ",lsl 12")))
    ((identification self) "rri")))

(define a64/bitfield
  (object (lambda (bv i op rd rn immr imms)
	    (set-word bv i
		      (fx-ior op immr)
		      (fx-ior (fixnum-ashl imms 10)
			      (fx-ior (fixnum-ashl rn 5) rd))))
    ((instruction-as-string self i op rd rn immr imms)
     (format nil "~a ~a,~a,#~d,#~d" (op-name op) (xname rd) (xname rn)
	     immr imms))
    ((identification self) "bitfield")))

(define a64/r2
  (object (lambda (bv i op2 rd rn rm)
	    (set-word bv i
		      (fx-ior #x1AC0 rm)
		      (fx-ior op2 (fx-ior (fixnum-ashl rn 5) rd))))
    ((instruction-as-string self i op2 rd rn rm)
     (format nil "~a ~a,~a,~a"
	     (cdr (assq op2 '((#x2000 . "lslv") (#x2400 . "lsrv")
			      (#x2800 . "asrv") (#x0C00 . "sdiv"))))
	     (xname rd) (xname rn) (xname rm)))
    ((identification self) "r2")))

;;; Rd = Ra + Rn*Rm, or Ra - Rn*Rm when SUB? is 1.
(define a64/r3
  (object (lambda (bv i op rd rn rm ra sub?)
	    (set-word bv i
		      (fx-ior op rm)
		      (fx-ior (fixnum-ashl sub? 15)
			      (fx-ior (fixnum-ashl ra 10)
				      (fx-ior (fixnum-ashl rn 5) rd)))))
    ((instruction-as-string self i op rd rn rm ra sub?)
     (format nil "~a~a ~a,~a,~a,~a" (op-name op) (if (fx= sub? 1) "-" "")
	     (xname rd) (xname rn) (xname rm) (xname ra)))
    ((identification self) "r3")))

;;; Rt and [Rn + imm12 * size].
(define a64/ldst
  (object (lambda (bv i op rt rn imm)
	    (field-check "imm12" imm 0 4095)
	    (set-word bv i
		      (fx-ior op (fixnum-ashr imm 6))
		      (fx-ior (fixnum-ashl (fixnum-logand imm 63) 10)
			      (fx-ior (fixnum-ashl rn 5) rt))))
    ((instruction-as-string self i op rt rn imm)
     (format nil "~a ~a,[~a,#~d*]" (op-name op) (xname rt) (xname rn) imm))
    ((identification self) "ldst")))

;;; Rt and [Rn + imm9]; OP is the scaled form's opcode.
(define a64/ldstu
  (object (lambda (bv i op rt rn imm)
	    (field-check "imm9" imm -256 255)
	    (let ((imm9 (fixnum-logand imm #x1ff)))
	      (set-word bv i
			(fx-ior (unscaled-op op) (fixnum-ashr imm9 4))
			(fx-ior (fixnum-ashl (fixnum-logand imm9 15) 12)
				(fx-ior (fixnum-ashl rn 5) rt)))))
    ((instruction-as-string self i op rt rn imm)
     (format nil "~au ~a,[~a,#~d]" (op-name op) (xname rt) (xname rn) imm))
    ((identification self) "ldstu")))

;;; Rt and [Rn + Wm, sxtw]; OP is the scaled form's opcode. Offsets are
;;; 32-bit T values, which may be negative.
(define a64/ldstr
  (object (lambda (bv i op rt rn rm)
	    (set-word bv i
		      (fx-ior (register-op op) rm)
		      (fx-ior #xC800 (fx-ior (fixnum-ashl rn 5) rt))))
    ((instruction-as-string self i op rt rn rm)
     (format nil "~a ~a,[~a,w~d,sxtw]" (op-name op) (xname rt) (xname rn) rm))
    ((identification self) "ldstr")))

;;; MOVZ, MOVN or MOVK of a 16-bit immediate, shifted by 16 * HW.
(define a64/movw
  (object (lambda (bv i op rd imm hw)
	    (field-check "imm16" imm 0 #xffff)
	    (set-word bv i
		      (fx-ior op (fx-ior (fixnum-ashl hw 5) (fixnum-ashr imm 11)))
		      (fx-ior (fixnum-ashl (fixnum-logand imm #x7ff) 5) rd)))
    ((instruction-as-string self i op rd imm hw)
     (format nil "~a ~a,#~x~a" (op-name op) (xname rd) imm
	     (if (fx= hw 0) "" ",lsl 16")))
    ((identification self) "movw")))

(define a64/br
  (object (lambda (bv i op rn)
	    (set-word bv i op (fixnum-ashl rn 5)))
    ((instruction-as-string self i op rn)
     (format nil "~a ~a" (op-name op) (xname rn)))
    ((identification self) "br")))

(define a64/nop
  (object (lambda (bv i)
	    (set-word bv i #xD503 #x201F))
    ((instruction-as-string self i) "nop")
    ((identification self) "nop")))

;;; CMP Xn, Wm, SXTW: whether the 64-bit Xn is Wm sign extended.
(define a64/cmp-sxtw
  (object (lambda (bv i rn rm)
	    (set-word bv i (fx-ior #xEB20 rm)
		      (fx-ior #xC000 (fx-ior (fixnum-ashl rn 5) 31))))
    ((instruction-as-string self i rn rm)
     (format nil "cmp ~a,~a,sxtw" (xname rn) (xname rm)))
    ((identification self) "cmp-sxtw")))

;;; The byte offset from instruction I to a code address: a fixnum offset,
;;; a mutable (offset) cell, (label . ib), the code after (template . ib),
;;; or (tp-offset . ib), the descriptor of the template at ib.
(define (code-offset i thing)
  (cond ((fixnum? thing) thing)
	((null? (cdr thing)) (car thing))
	((not (ib-address (cdr thing)))
	 (bug "code address ~s of ~s is not laid out" (car thing)
	      (ib-node (cdr thing))))
	(else
	 (let ((addr (ib-address (cdr thing))))
	   (fx- (xcase (car thing)
		  ((label) addr)
		  ((template) (fx+ addr 12))
		  ((tp-offset) (fx+ addr *offset-from-template*)))
		i)))))

;;; ADR Rd, the code address TARGET.
(define a64/adr
  (object (lambda (bv i rd target)
	    (let* ((off (field-check "adr" (code-offset i target)
				     #x-100000 #xfffff))
		   (immhi (fixnum-logand (fixnum-ashr off 2) #x7ffff)))
	      (set-word bv i
			(fx-ior #x1000
				(fx-ior (fixnum-ashl (fixnum-logand off 3) 13)
					(fixnum-ashr immhi 11)))
			(fx-ior (fixnum-ashl (fixnum-logand immhi #x7ff) 5) rd))))
    ((instruction-as-string self i rd target)
     (format nil "adr ~a,~d" (xname rd) (fx+ i (code-offset i target))))
    ((identification self) "adr")))

;;; Rd = Rn + VALUE, where VALUE is a label difference known only once the
;;; code is laid out (see LABEL-VALUE): two instructions, an add or
;;; subtract of the low 12 bits (PART 0), then of the next 12 (PART 1).
(define a64/label-add
  (object (lambda (bv i part rd rn lit)
	    (let* ((v (label-value (fx- i (fx* part 4)) lit))
		   (op (if (fx< v 0) op/subi-w op/addi-w))
		   (a (if (fx< v 0) (fx- 0 v) v)))
	      (field-check "label difference" a 0 #xffffff)
	      (if (fx= part 0)
		  (a64/rri bv i op rd rn (fixnum-logand a #xfff) 0)
		  (a64/rri bv i op rd rd (fixnum-ashr a 12) 1))))
    ((instruction-as-string self i part rd rn lit)
     (format nil "add ~a,~a,~d [~d]" (xname rd) (xname rn)
	     (label-value (fx- i (fx* part 4)) lit) part))
    ((identification self) "label-add")))

(define (label-value i lit)
  (xcase (car lit)
    ((handler-diff)
     (fx- (fx+ (ib-address (cadr lit)) 12)
	  (ib-address (cddr lit))))
    ((label-offset)
     (fx- (ib-address (cdr lit)) i))))

;;; Branches. CC is a list whose car is a jump-op and whose cdr says what
;;; it tests: () for an unconditional branch (jump-op/jabs), (flags), the
;;; condition flags, which an instruction before this one set, or (cbz
;;; reg), a register compared with zero (only jump-op/j= and jump-op/jn=).

(define (jump-op->cond jump-op)
  (if (fx>= jump-op 0)
      (vref '#(14 1 12 10 8 2 5 7) jump-op)
      (vref '#(14 0 13 11 9 3 4 6) (fx- 0 jump-op))))

(define (cond->string c)
  (vref '#("eq" "ne" "hs" "lo" "mi" "pl" "vs" "vc" "hi" "ls" "ge" "lt"
		"gt" "le" "al" "nv") c))

(define a64/bcc
  (object (lambda (bv i cc target)
	    (let ((off (fixnum-ashr (code-offset i target) 2)))
	      (cond ((or (null? (cdr cc))
			 (fx= (car cc) jump-op/jabs))
		     (field-check "b" off #x-2000000 #x1ffffff)
		     (set-word bv i
			       (fx-ior (if (fx= (car cc) jump-op/jl) #x9400 #x1400)
				       (fixnum-logand (fixnum-ashr off 16) #x3ff))
			       (fixnum-logand off #xffff)))
		    (else
		     (field-check "b.cond" off #x-40000 #x3ffff)
		     (let ((imm19 (fixnum-logand off #x7ffff)))
		       (receive (op low)
			        (xcase (cadr cc)
				  ((flags)
				   (return #x5400 (jump-op->cond (car cc))))
				  ((cbz)
				   (return (xselect (car cc)
					     ((jump-op/j=) #x3400)
					     ((jump-op/jn=) #x3500))
					   (caddr cc))))
			 (set-word bv i
				   (fx-ior op (fixnum-ashr imm19 11))
				   (fx-ior (fixnum-ashl (fixnum-logand imm19 #x7ff) 5)
					   low))))))))
    ((instruction-as-string self i cc target)
     (let ((to (fx+ i (code-offset i target))))
       (cond ((or (null? (cdr cc)) (fx= (car cc) jump-op/jabs))
	      (format nil "~a ~d" (if (fx= (car cc) jump-op/jl) "bl" "b") to))
	     ((eq? (cadr cc) 'flags)
	      (format nil "b.~a ~d" (cond->string (jump-op->cond (car cc))) to))
	     (else
	      (format nil "~a ~a,~d" (if (fx= (car cc) jump-op/j=) "cbz" "cbnz")
		      (xname (caddr cc)) to)))))
    ((identification self) "bcc")))

(define jbr-inst a64/bcc)

;;; The encoding of the logical immediate VALUE in a 32-bit operation, as
;;; (immr . imms), or #f. These are the values with one run of ones,
;;; possibly wrapping around from bit 31 to bit 0, other than 0 and -1.
;;; VALUE is a fixnum, its 32-bit two's complement meant when negative.

(define (logical-immediate value)
  (cond ((or (fx= value 0) (fx= value -1)) nil)
	((fx> value 0) (one-run value nil))
	(else (one-run (fixnum-lognot value) t))))

;;; Encode the run of ones of BITS (positive), or of its complement when
;;; COMPLEMENT?.
(define (one-run bits complement?)
  (iterate loop ((s 0) (b bits))
    (cond ((fx= (fixnum-logand b 1) 0)
	   (loop (fx+ s 1) (fixnum-ashr b 1)))
	  (else
	   (iterate count ((k 0) (r b))
	     (cond ((fx= (fixnum-logand r 1) 1)
		    (count (fx+ k 1) (fixnum-ashr r 1)))
		   ((fxn= r 0) nil)		; more than one run
		   ((not complement?)
		    (cons (fixnum-logand (fx- 32 s) 31) (fx- k 1)))
		   (else
		    ;; The ones are bits s+k to s-1, wrapping: 32-k of them.
		    (cons (fixnum-logand (fx- 32 (fx+ s k)) 31)
			  (fx- (fx- 32 k) 1)))))))))
