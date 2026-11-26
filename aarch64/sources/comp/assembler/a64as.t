(herald a64as)

;;; Laying out basic blocks and the branches between them, from mipsas.t.
;;; AArch64 has no delay slots: each branch is one instruction, and the
;;; compare before a conditional one sets the condition flags.

(define maybe-pushfr 'maybe-pushfr)
(define maybe-popfr 'maybe-popfr)

(define (branch-target l)
  (cond ((fixnum? l) l)
	((and (node? l) (eq? (lambda-strategy l) strategy/heap))
	 (cons 'template (maybe-cons-an-ib l)))
	(else
	 (cons 'label (maybe-cons-an-ib l)))))

(define (emit-jump 1tag)
  (cond ((and (node? 1tag)
	      (lambda-node? 1tag)
	      (eq? (lambda-strategy 1tag) strategy/heap))
	 (push (ib-instructions *current-ib*)
	       (list jbr-inst nil (list jump-op/jabs)
		     (cons 'template (maybe-cons-an-ib 1tag)))))
	(else
	 (set (ib-cc *current-ib*) (list jump-op/jabs))
	 (let ((1next (maybe-cons-an-ib 1tag)))
	   (set (ib-1next *current-ib*) 1next)
	   (push (ib-previous 1next) *current-ib*)))))

;;; Branch to L with the link register set to the address OFFSET bytes
;;; past the branch: the address after it, or after the template that
;;; follows it when OFFSET is 12.
(define (emit-branch-and-link l . offset)
  (emit-adr link-reg (fx+ 8 (if offset (car offset) 0)))
  (emit-branch-to l))

(define (emit-branch-to l)
  (push (ib-instructions *current-ib*)
	(list jbr-inst nil (list jump-op/jabs) (branch-target l))))

(define (emit-branch l)
  (push (ib-instructions *current-ib*)
	(list jbr-inst nil (list jump-op/jabs)
	      (cons 'label (maybe-cons-an-ib l)))))

(define (emit-avoid-jump 1tag)
  (set (ib-avoid-jump? *current-ib*) '#t)
  (emit-jump 1tag))

;;; Branch to 1TAG if REG1 compares with REG2 as CC says, and else to
;;; 0TAG. REG1 may be FLAGS, for flags an instruction already set.
(define (emit-compare cc reg1 reg2 1tag 0tag)
  (set (ib-cc *current-ib*) (compare-and-test cc reg1 reg2))
  (let ((1next (maybe-cons-an-ib 1tag)))
    (set (ib-1next *current-ib*) 1next)
    (push (ib-previous 1next) *current-ib*))
  (and 0tag
       (let ((0next (maybe-cons-an-ib 0tag)))
	 (set (ib-0next *current-ib*) 0next)
	 (push (ib-previous 0next) *current-ib*))))

;;; Emit the compare for CC, and return the branch's test (see a64/bcc).
(define (compare-and-test cc reg1 reg2)
  (cond ((eq? reg1 'flags)
	 (list cc 'flags))
	((and (memq? cc (list jump-op/j= jump-op/jn=))
	      (or (eq? reg2 zero) (eq? reg1 zero)))
	 (list cc 'cbz (rnum (src-register (if (eq? reg2 zero) reg1 reg2)))))
	(else
	 (emit-cmp reg1 reg2)
	 (list cc 'flags))))

(define (assembly-list is bv)
  (do ((is is (cdr is))
       (i 0 (fx+ i CELL)))
      ((null? is) repl-wont-print)
    (format t "~&~d:~8t" i)
    (write-i-bytes bv i)
    (destructure (((op comment . args) (car is)))
      (format t "~20t~a~40t" (apply instruction-as-string op i args))
      (if comment
	  (apply format t (car comment) (cdr comment))))))

(define (assemble-bits size is)
  (let ((code (make-bytev size)))
    (set *is* is)
    (set *bits* code)
    (do ((is is (cdr is))
	 (i 0 (fx+ i CELL)))
	((null? is)
	 (format *noise+terminal* "~&; assembled ~d bytes~%" size)
	 code)
      (destructure (((op comment . args) (car is)))
	(apply op code i args)))))

(define (add-to-front block)
  (cond ((or (not block) (ib-address block)))
	((fx> (length (ib-previous block)) 1)
	 (push *blocks-pending* block))
	(else
	 (modify *blocks-pending* (lambda (x) (append! x (list block)))))))

(define (linearize-code-blocks i is)
  (if (null? *blocks-pending*)
      (return i is)
      (let ((ib (pop *blocks-pending*)))
	(cond ((ib-address ib) (linearize-code-blocks i is))
	      (else
	(set (ib-address ib) i)
	(iterate loop ((i i) (ib ib) (newis (ib-instructions ib)) (is is))
	  (cond ((null? newis)
		 (let ((0next (ib-0next ib))
		       (1next (ib-1next ib)))
		   (cond ((not 0next)
			  (cond ((null? 1next)
				 (linearize-code-blocks i is))
				((and (not (ib-avoid-jump? ib))
				      (any? ib-avoid-jump?
					    (ib-previous 1next))
				      (not (ib-address 1next)))
				 (add-to-front (ib-0next 1next))
				 (add-to-front (ib-1next 1next))
				 (add-jump-no-return 1next i is))
				((not (ib-address 1next))
				 (set (ib-address 1next) i)
				 (loop i 1next (ib-instructions 1next) is))
				(else
				 (add-jump-no-return 1next i is))))
			 ((not (ib-address 1next))
			  (add-to-front 0next)
			  (modify (car (ib-cc ib)) reverse-branch)
			  (receive (i is) (add-jump 0next i is (ib-cc ib))
			    (set (ib-address 1next) i)
			    (loop i 1next (ib-instructions 1next) is)))
			 ((not (ib-address 0next))
			  (receive (i is) (add-jump 1next i is (ib-cc ib))
			    (set (ib-address 0next) i)
                            (loop i 0next (ib-instructions 0next) is)))
			 ((preferred-arm? 0next 1next)
			  (modify (car (ib-cc ib)) reverse-branch)
			  (receive (i is) (add-jump 0next i is (ib-cc ib))
			    (add-jump-no-return 1next i is)))
			 (else
			  (receive (i is) (add-jump 1next i is (ib-cc ib))
			    (add-jump-no-return 0next i is))))))
		(else
		 (select (caar newis)
		   ((maybe-pushfr)
		    (receive (is incr)
		             (figure-pushfr is (lambda-max-temps (caddr (car newis))))
		      (loop (fx+ i incr) ib (cdr newis) is)))
		   ((maybe-popfr)
		    (receive (is incr)
		             (figure-popfr is (lambda-max-temps (caddr (car newis))))
		      (loop (fx+ i incr) ib (cdr newis) is)))
		   (else
		    (loop (fx+ i CELL) ib (cdr newis) (cons (car newis) is))))))))))))

(define (preferred-arm? ib1 ib2)
  (let ((node1 (ib-node ib1))
	(node2 (ib-node ib2)))
    (and (node? node1)
	 (node? node2)
	 (fx< (lambda-trace node1) (lambda-trace node2)))))

(define (reverse-branch cc)
  (select cc
    ((jump-op/jabs jump-op/jl) cc)
    (else (- cc))))

;;; Push and pop a stack frame of N registers; IS is in reverse order.

(define (figure-pushfr is n)
  (cond ((fx= n 0) (return is 0))
	(else
	 (let ((bump (if (fx= n 1) 4 (* (fx+ (fx- n *real-registers*) 2) 4)))
	       (sp (rnum SP)))
	   (return
	    `((,a64/ldst () ,op/str-w ,(rnum LINK-REG) ,sp
			 ,(fixnum-ashr (fx- bump 4) 2))
	      (,a64/rri () ,op/subi-w ,sp ,sp ,bump 0)
	      ,@is)
	    (fx* CELL 2))))))

(define (figure-popfr is n)
  (cond ((fx= n 0) (return is 0))
	(else
	 (let ((bump (if (fx= n 1) 4 (* (fx+ (fx- n *real-registers*) 2) 4)))
	       (sp (rnum SP)))
	   (return
	    `((,a64/rri () ,op/addi-w ,sp ,sp ,bump 0)
	      (,a64/ldst () ,op/ldr-w ,(rnum LINK-REG) ,sp
			 ,(fixnum-ashr (fx- bump 4) 2))
	      ,@is)
	    (fx* CELL 2))))))

(define (add-jump-no-return next i is)
  (receive (i is) (add-jump next i is (list jump-op/jabs))
    (linearize-code-blocks i is)))

(define (add-jump next i is cc)
  (return (fx+ i CELL)
	  (cons (list jbr-inst nil cc (cons 'label next)) is)))
