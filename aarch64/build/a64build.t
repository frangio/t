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
(*define user-env 'a64-init
(lambda ()
(orbit-a64-init 't3_primops)
(set (table-entry *modules* 'bignum) '(osys risc_bignum))
(load-quietly '(t3_primops mipsconstants t) orbit-env)
(set (tc-syntax-table) (env-syntax-table t-implementation-env))))
