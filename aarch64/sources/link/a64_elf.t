(herald a64_elf)

;;; The AArch64 linker (a64_link) and suspender write the T image as an ELF
;;; relocatable object for 64-bit little-endian AArch64, which the runtime
;;; is linked with on Linux. From sparc_elf.t, the SPARC version:
;;;   1 .image, the image: the pure area, then the impure area.
;;;   2 .rela.image, R_AARCH64_ABS32 relocations of words in .image, each
;;;     written by ELF-RELA: against symbol 1, .image itself, with the
;;;     offset in the image as the addend, or against the undefined symbol
;;;     of a C function that T calls.
;;;   3 .symtab: the null symbol, .image's section symbol, then CYMS, global
;;;     symbols that each write their Elf64_Sym (with ELF-SYMBOL) given
;;;     their name's offset.
;;;   4 .strtab and 5 .shstrtab, the names of the symbols and sections.
;;; The caller writes WRITE-ELF-HEADER, the image, the relocations, then
;;; WRITE-ELF-TABLES. SIZE is the image's size, a multiple of 16, and
;;; RELOCS the number of relocations.

(define-constant %%elf-image-offset 64)
(define-constant %%elf-rela-size 24)
(define-constant %%elf-sym-size 24)
(define-constant %%elf-shstrtab-size 48)
(define-constant %%r-aarch64-abs32 258)

(define (write-elf-header stream size relocs cyms)
  (elf-half stream #x457f)              ; \177ELF
  (elf-half stream #x464c)
  (elf-half stream #x0102)              ; 64-bit, little-endian
  (elf-half stream #x0001)              ; version 1, System V ABI
  (elf-word stream 0)
  (elf-word stream 0)
  (elf-half stream 1)                   ; ET_REL
  (elf-half stream 183)                 ; EM_AARCH64
  (elf-word stream 1)                   ; version
  (elf-xword stream 0)                  ; no entry point
  (elf-xword stream 0)                  ; no program headers
  (elf-xword stream (fx+ (elf-strtab-offset size relocs cyms)
                         (fx+ (elf-strtab-size cyms) %%elf-shstrtab-size)))
  (elf-word stream 0)                   ; flags
  (elf-half stream 64)                  ; header size
  (elf-half stream 0)
  (elf-half stream 0)
  (elf-half stream 64)                  ; section header size
  (elf-half stream 6)                   ; sections
  (elf-half stream 5))                  ; .shstrtab

;;; An Elf64_Rela: the word at OFFSET in .image gets the address of symbol
;;; SYM plus ADDEND.
(define (elf-rela stream offset sym addend)
  (elf-xword stream offset)
  (elf-word stream %%r-aarch64-abs32)
  (elf-word stream sym)
  (elf-xword stream addend))

;;; An Elf64_Sym for a global symbol named at offset NAME in .strtab: at
;;; offset VALUE in .image, or undefined if VALUE is false.
(define (elf-symbol stream name value)
  (elf-word stream name)
  (elf-byte stream #x10)                ; STT_NOTYPE, global
  (elf-byte stream 0)
  (elf-half stream (if value 1 0))
  (elf-xword stream (or value 0))
  (elf-xword stream 0))

(define (write-elf-tables stream size relocs cyms)
  (let* ((rela (fx+ %%elf-image-offset size))
         (symtab (fx+ rela (fx* relocs %%elf-rela-size)))
         (strtab (elf-strtab-offset size relocs cyms))
         (strtab-size (elf-strtab-size cyms))
         (shstrtab (fx+ strtab strtab-size)))
    ;; .symtab: the null symbol, and .image's
    (elf-xword stream 0)
    (elf-xword stream 0)
    (elf-xword stream 0)
    (elf-word stream 0)
    (elf-byte stream 3)                 ; STT_SECTION, local
    (elf-byte stream 0)
    (elf-half stream 1)                 ; .image
    (elf-xword stream 0)
    (elf-xword stream 0)
    (iterate loop ((a 1) (l cyms))
      (cond ((not (null? l))
             ((car l) stream a)
             (loop (fx+ a (fx+ (string-length (cymbal-thunk.stryng (car l))) 1))
                   (cdr l)))))
    ;; .strtab, padded to 8 bytes
    (elf-byte stream 0)
    (walk (lambda (cym)
            (write-string stream (cymbal-thunk.stryng cym))
            (elf-byte stream 0))
          cyms)
    (do ((i (elf-strtab-length cyms) (fx+ i 1)))
        ((fx= i strtab-size))
      (elf-byte stream 0))
    ;; .shstrtab, 46 bytes padded to 48
    (elf-byte stream 0)
    (walk (lambda (name)
            (write-string stream name)
            (elf-byte stream 0))
          '(".image" ".rela.image" ".symtab" ".strtab" ".shstrtab"))
    (elf-byte stream 0)
    (elf-byte stream 0)
    ;; Section headers: name, type, flags, offset, size, link, info,
    ;; alignment, entry size.
    (elf-section stream 0 0 0 0 0 0 0 0 0)
    (elf-section stream 1 1 7 %%elf-image-offset size 0 0 16 0) ; PROGBITS, rwx
    (elf-section stream 8 4 #x40 rela (fx* relocs %%elf-rela-size) 3 1 8
                 %%elf-rela-size)                               ; RELA, of 1
    (elf-section stream 20 2 0 symtab (fx- strtab symtab) 4 2 8
                 %%elf-sym-size)                                ; SYMTAB
    (elf-section stream 28 3 0 strtab strtab-size 0 0 1 0)      ; STRTAB
    (elf-section stream 36 3 0 shstrtab %%elf-shstrtab-size 0 0 1 0)))

(define (elf-section stream name type flags offset size link info align entsize)
  (elf-word stream name)
  (elf-word stream type)
  (elf-xword stream flags)
  (elf-xword stream 0)                  ; address
  (elf-xword stream offset)
  (elf-xword stream size)
  (elf-word stream link)
  (elf-word stream info)
  (elf-xword stream align)
  (elf-xword stream entsize))

(define (elf-strtab-offset size relocs cyms)
  (fx+ (fx+ %%elf-image-offset size)
       (fx+ (fx* relocs %%elf-rela-size)
            (fx* (fx+ (length cyms) 2) %%elf-sym-size))))

(define (elf-strtab-length cyms)
  (do ((l cyms (cdr l))
       (n 1 (fx+ n (fx+ (string-length (cymbal-thunk.stryng (car l))) 1))))
      ((null? l) n)))

(define (elf-strtab-size cyms)
  (fixnum-logand (fx+ (elf-strtab-length cyms) 7) -8))

;;; Little-endian. T's values are 32 bits; the upper half of an Elf64_Xword
;;; is 0.
(define (elf-xword stream n)
  (elf-word stream n)
  (elf-word stream 0))

(define (elf-word stream n)
  (elf-half stream n)
  (elf-half stream (fixnum-ashr n 16)))

(define (elf-half stream n)
  (elf-byte stream n)
  (elf-byte stream (fixnum-ashr n 8)))

(define (elf-byte stream n)
  (writec stream (ascii->char (fixnum-logand n 255))))
