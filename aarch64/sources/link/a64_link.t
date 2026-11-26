(herald a64_link (env t (link defs)))

;;; The AArch64 linker, from pmax_link.t, with its ECOFF writer replaced
;;; by an ELF one (a64_elf.t, which the caller loads first).

(define (link modules out-spec)
  (really-link modules 'ao out-spec 'o))

(define-constant TEXT-SYM 1)
(define-constant DATA-SYM 3)

(lset reloc-length 0)
(lset pure-size 0)

(define (write-vcell-header var stream)
  (write-byte stream (if (eq? (var-node-defined var) 'define)
			 (fx+ header/vcell 128)
			 header/vcell))
  (write-byte stream 0)
  (write-byte stream (if (fx= (vector-length (var-node-refs var))
			      0)
			 0
			 -1))
  (write-byte stream 0))
    
(define-constant %%d-ieee-size 53)
(define-constant %%d-ieee-excess 1023)

(define (write-double-float stream float)
  (receive (sign mantissa exponent)
           (normalized-float-parts float
                                   %%d-ieee-size 
                                   %%d-ieee-excess 
                                   t)
    (write-int stream header/double-float)
    (write-half stream (bignum-bit-field mantissa 0 16)) 
    (write-half stream (bignum-bit-field mantissa 16 16))
    (write-half stream (bignum-bit-field mantissa 32 16))
    (write-half stream (fx+ (fixnum-ashl sign 15)
                            (fx+ (fixnum-ashl exponent 4)
                                 (bignum-bit-field mantissa 48 4)))))) 
  

(define (vgc-copy-foreign foreign)
  (let* ((heap (lstate-impure *lstate*))
         (addr (area-frontier heap))
         (name (foreign-object-name foreign))
         (desc (object nil
                 ((heap-stored self) (lstate-impure *lstate*))
                 ((heap-offset self) addr)
                 ((write-descriptor self stream)
                  (write-data stream (fx+ addr tag/extend)))
                 ((write-store self stream)
                  (write-int stream header/foreign)
                  (write-slot name stream)
                  (write-int stream 0)))))
    (set (area-frontier heap) (fx+ addr 12))
    (set-table-entry *reloc-table* foreign desc)
    (generate-slot-relocation name (fx+ addr 4))
    (push (area-objects heap) desc)                
    (cymbal-thunk (symbol->string name) nil)
    ;; Against its symbol, after the null and section symbols.
    (reloc-thunk (fx+ addr 8) (fx+ (lstate-symbol-count *lstate*) 2) #x90)
    (modify (lstate-symbol-count *lstate*) (lambda (x) (fx+ x 1)))
    desc))

(define (relocate-unit-variable var addr external?)
  (let ((area (lstate-impure *lstate*))
        (type (var-value-type var)))
   (cond (type
    ;; Only the entry points that start.S jumps to: other names would
    ;; clash with the runtime's.
    (cond ((and external? (neq? (var-node-value var) NONVALUE)
                (memq? (var-node-name var) '(big_bang interrupt_dispatcher)))
           (cymbal-thunk (string-downcase! (symbol->string (var-node-name var)))
                         (unit-var-value (var-node-value var)))
           (modify (lstate-symbol-count *lstate*) (lambda (x) (fx+ x 1)))))
    (if (fx= type DATA-SYM)
        (reloc-thunk addr DATA-SYM #x10)
        (reloc-thunk addr TEXT-SYM #x10))))))


(define (var-value-type var)
  (let ((value (var-node-value var)))
    (cond ((eq? value NONVALUE) 
           (vgc (var-node-name var))
           nil)
          ((unit-loc? value) DATA-SYM)
          (else
           (let ((desc (vgc value)))
             (if (eq? (heap-stored desc) (lstate-impure *lstate*))
                 DATA-SYM                                                                
                 TEXT-SYM))))))

(define (generate-slot-relocation obj slot-address)
  (cond ((or (fixnum? obj) (char? obj) (eq? obj '#t)))
        ((eq? (heap-stored (vgc obj)) (lstate-impure *lstate*))
         (reloc-thunk slot-address DATA-SYM #x10))
        (else
         (reloc-thunk slot-address TEXT-SYM #x10))))

(define (text-relocation addr)
  (reloc-thunk addr TEXT-SYM #x10))

(define (data-relocation addr)
  (reloc-thunk addr DATA-SYM #x10))

(define (reloc-thunk address lw hb)
  (push (lstate-data-reloc *lstate*)
        (cons address (cons lw hb))))
            
(lset the-string-table nil)

;;; A global symbol, undefined (a C function) if VALUE is false, else at
;;; offset VALUE in the impure area.
(define (cymbal-thunk stryng value)
 (push (lstate-symbols *lstate*)
  (object (lambda (stream a)
            (elf-symbol stream a (and value (fx+ pure-size value))))
          ((cymbal-thunk.stryng self) stryng))))

(define-operation (cymbal-thunk.stryng thunk))


(define (write-slot obj stream)
  (cond ((table-entry *reloc-table* obj)
         => (lambda (desc) (write-descriptor desc stream)))
        ((fixnum? obj)
         (write-fixnum stream obj))
        ((char? obj)
         (write-int stream (fx+ (fixnum-ashl (char->ascii obj) 8)
                                 header/char)))
        ((eq? obj '#t)
         (write-int stream header/true))
        (else
         (error "bad immediate type ~s" obj))))

(define-integrable (write-data stream int)
  (write-int stream (fx+ pure-size int)))

(define (write-int stream int)
  (cond ((and (not (null? pending-relocs))
              (fx= (car (car pending-relocs)) image-position))
         (let ((item (car pending-relocs)))
           (if (fxn= (cddr item) #x90)
               (set (cadr item) int)))
         (pop pending-relocs)))
  (write-half stream int)
  (let ((int (fixnum-ashr int 16)))
    (write-half stream int)))

(define (write-half stream int)
  (write-byte stream int)
  (let ((int (fixnum-ashr int 8)))
    (write-byte stream int)))

(define-integrable (write-byte stream n)
  (set image-position (fx+ image-position 1))
  (writec stream (ascii->char (fixnum-logand n 255))))

;;; linker.t's WRITE-BLOCK, counting the bytes it writes, from START up to
;;; LEN.
(let ((write-block-1 write-block))
  (set write-block
       (lambda (port obj start len)
         (if (fx> len start)
             (set image-position (fx+ image-position (fx- len start))))
         (write-block-1 port obj start len))))

(define (write-fixnum stream fixnum)
  (write-half stream (fixnum-ashl fixnum 2))
  (write-half stream (fixnum-ashr fixnum 14)))



;;; Each relocation's addend is the word that the image has at its address,
;;; an offset in the image, which WRITE-INT notes as it writes the image.
;;; IMAGE-POSITION counts the bytes of the image written so far, and
;;; PENDING-RELOCS are the relocations at or after it, in order.

(lset image-position 0)
(lset pending-relocs '())

(define (write-link-file stream)
  (pad-area (lstate-pure *lstate*))
  (pad-area (lstate-impure *lstate*))
  (set pure-size (area-frontier (lstate-pure *lstate*)))
  (let ((size (fx+ pure-size (area-frontier (lstate-impure *lstate*))))
        (relocs (sort-list! (lstate-data-reloc *lstate*)
                            (lambda (x y) (fx< (car x) (car y)))))
        (cyms (reverse (lstate-symbols *lstate*))))
    (walk (lambda (item) (set (car item) (fx+ pure-size (car item)))) relocs)
    (write-elf-header stream size (length relocs) cyms)
    (set image-position 0)
    (set pending-relocs relocs)
    (write-area stream (lstate-pure *lstate*))
    (write-area stream (lstate-impure *lstate*))
    (if (or (fxn= image-position size) (not (null? pending-relocs)))
        (error "image is ~d bytes, not ~d, or a relocated word was not written"
               image-position size))
    (walk (lambda (item)
            (destructure (((offset . (lw . hb)) item))
              (if (fx= hb #x90)
                  (elf-rela stream offset lw 0)
                  (elf-rela stream offset 1 lw))))
          relocs)
    (write-elf-tables stream size (length relocs) cyms)))

(define (write-area stream area)
  (walk (lambda (x) (write-store x stream))
        (reverse! (area-objects area))))

;;; The map: each global whose value is a procedure of the system or
;;; another object in the impure area, with its offset in that area
;;; (tagged, for a procedure).
(define (write-map-entry stream name value)
  (cond ((unit-loc? value)
         (format stream "~a ~d~%" name (unit-var-value value)))
        ((table-entry *reloc-table* value)
         => (lambda (desc)
              (if (eq? (heap-stored desc) (lstate-impure *lstate*))
                  (format stream "~a ~d~%" name (heap-offset desc)))))))

(define (pad-area area)
  (let ((rem (fixnum-remainder (area-frontier area) 16)))
    (cond ((fxn= rem 0)
	   (modify (area-frontier area)
		   (lambda (x) (fx+ x (fx- 16 rem))))
	   (do ((i (fx- 16 rem) (fx- i 4)))
	       ((fx= i 0))
	     (push (area-objects area)
		   (object nil
		     ((write-store self stream)
		      (write-int stream 0)))))))))
