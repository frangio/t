(herald a64build)
;;; Like pmaxbuild.t's compile-support, for the AArch64 cross compiler.
(*define user-env 'compile-support
(lambda ()
(orbit-a64-setup 't3_primops)
(create-support '(t3_primops mipsconstants) '(t3_primops mipsconstants))
(load '(t3_primops mipsconstants t) orbit-env)
(orbit-a64-setup 't3_primops)
(orbit-init 'base)
(set (orbit-syntax-table) primop-syntax-table)
(set *compile-primops?* nil)
(create-support '(t3_primops mipsprimops)   '(t3_primops mipsprimops))
(create-support '(t3_primops mipsarith)     '(t3_primops mipsarith))
(create-support '(t3_primops locations)    '(t3_primops locations))
(create-support '(t3_primops mipslow)       '(t3_primops mipslow))
(create-support '(t3_primops predicates)       '(t3_primops predicates))
(orbit-init 'base
            'constants 'primops 'arith 'locations 'low 'predicates)
(create-support '(t3_primops open)    '(t3_primops open))
(create-support '(t3_primops aliases) '(t3_primops aliases))
(create-support '(t3_primops carcdr)  '(t3_primops carcdr))
(create-support '(t3_primops mipsgenarith)  '(t3_primops mipsgenarith))))

;;; After compile-support: set up to compile the system's files, as
;;; pmaxbuild.t's compile-sources does.
(define (a64-init)
  (orbit-a64-init 't3_primops)
  (set (table-entry *modules* 'bignum) '(osys risc_bignum))
  ;; Primop comexes in .ai files hold AArch64 code; never run them here,
  ;; evaluate the primops from source instead (inf_files.t).
  (*define orbit-env 'installable-comex? (lambda (c) (ignore c) nil))
  (load-quietly '(t3_primops mipsconstants t) orbit-env)
  (set (tc-syntax-table) (env-syntax-table t-implementation-env)))
(*define user-env 'a64-init a64-init)

;;; Compile the system and the linker (pmaxbuild.t's compile-sources,
;;; without compiling the primops' code generators, which would put AArch64
;;; code into this SPARC compiler).
(*define user-env 'compile-system
(lambda ()
(a64-init)
(define (comsys system)
  (walk (lambda (file)
	  (xcase (car file)
            ((osys)
	     (set (tc-syntax-table) (env-syntax-table t-implementation-env))
	     (comfile file))
	    ((t3_primops)
	     (set (tc-syntax-table) primop-syntax-table)
	     (bind ((write-support-file false))
	       (comfile file)))))
	(xcase system
	  ((t) *t-system*))))
(set (orbit-syntax-table) primop-syntax-table)
(comfile '(t3_primops base))
(set (orbit-syntax-table) (env-syntax-table t-implementation-env))
(load '(osys a64_files) orbit-env)
(comsys 't)
(walk comfile '((link defs) (link linker) (link a64_elf) (link a64_link)
                (link lp_table)
                (link suspend)
                (tscheme scheme) (tscheme syntax) (tscheme system)
                (tscheme runtime) (tscheme compiler)))))

;;; Link the system without the compiler into the image FILE.o.
(*define user-env 'link-system
(lambda (file)
(let ((link-env (make-locale orbit-env 'link-env)))
  (load '(link defs) link-env)
  (load '(link linker) link-env)
  (load '(link a64_elf) link-env)
  (load '(link a64_link) link-env)
  (load '(t3_primops mipsconstants t) link-env)
  (load '(osys a64_files) orbit-env)
  (set (repl-results) nil)
  (gc)
  ((*value link-env 'link) *t-system* file))))
