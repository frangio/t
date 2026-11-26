(herald a64_link (env t (link defs)))

;;; The AArch64 linker, from pmax_link.t, with its ECOFF writer replaced
;;; by the simpler format that WRITE-LINK-FILE describes.

;;; Look at a Unix a.out description and template.doc

(define (link modules out-spec)
  (really-link modules 'ao out-spec 'o))

(define-constant RELOC-SIZE 8)
(define-constant MAGIC #x162)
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
    (cymbal-thunk (symbol->string name) 0)
    (reloc-thunk (fx+ addr 8) (lstate-symbol-count *lstate*) #x90)
    (modify (lstate-symbol-count *lstate*) (lambda (x) (fx+ x 1)))
    desc))

(define (relocate-unit-variable var addr external?)
  (let ((area (lstate-impure *lstate*))
        (type (var-value-type var)))
   (cond (type
    (cond ((and external? (neq? (var-node-value var) NONVALUE))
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

(define (cymbal-thunk stryng value)
 (push (lstate-symbols *lstate*)
  (object (lambda (stream)
            (if (fx= value 0)            ; undefined external (foreign)
                (write-int stream 0)
                (write-data stream value))
            (write-int stream (string-length stryng))
            (write-string stream stryng))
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
  (write-half stream int)
  (let ((int (fixnum-ashr int 16)))
    (write-half stream int)))

(define (write-half stream int)
  (write-byte stream int)
  (let ((int (fixnum-ashr int 8)))
    (write-byte stream int)))

(define-integrable (write-byte stream n)
  (writec stream (ascii->char (fixnum-logand n 255))))

(define (write-fixnum stream fixnum)
  (write-half stream (fixnum-ashl fixnum 2))
  (write-half stream (fixnum-ashr fixnum 14)))



;;; The image, all little-endian 32-bit words:
;;;   magic #x34364154 ("TA64"), text size, data size, the number of
;;;   relocations and the number of symbols;
;;;   text, then data, each a multiple of 16 bytes;
;;;   relocations, each the image offset of a word and then its kind:
;;;     TEXT-SYM or DATA-SYM: the word is an image offset;
;;;     #x10000 + n: the word is the address of symbol n, plus its value;
;;;   symbols, each a value (an image offset, or 0 for an undefined
;;;   symbol: a C function T calls), the length of its name, and the name.

(define (write-link-file stream)
  (modify (lstate-symbols *lstate*) reverse!)
  (pad-area (lstate-pure *lstate*))
  (pad-area (lstate-impure *lstate*))
  (set pure-size (area-frontier (lstate-pure *lstate*)))
  (write-half stream #x4154)
  (write-half stream #x3436)
  (write-int stream (area-frontier (lstate-pure *lstate*)))
  (write-int stream (area-frontier (lstate-impure *lstate*)))
  (write-int stream (length (lstate-data-reloc *lstate*)))
  (write-int stream (length (lstate-symbols *lstate*)))
  (write-area stream (lstate-pure *lstate*))
  (write-area stream (lstate-impure *lstate*))
  (walk (lambda (item)
	  (destructure (((addr . (lw .  hb)) item))
	    (write-data stream addr)
	    (write-int stream (if (fx= hb #x90) (fx+ #x10000 lw) lw))))
        (sort-list! (lstate-data-reloc *lstate*)
                    (lambda (x y) (fx< (car x) (car y)))))
  (walk (lambda (cym) (cym stream)) (lstate-symbols *lstate*)))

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
