/*
 * sunos_brk: SunOS's break(2), whose memory is executable, as on SunOS.
 *
 * NetBSD's sys_obreak, which COMPAT_SUNOS uses for SunOS's break, maps new
 * memory read-write only. SunOS programs may run code there: T keeps its
 * heaps in break memory and runs compiled code it loads into them. This
 * module makes the SunOS emulation's break call sys_obreak and then make
 * the pages it added executable too. NetBSD programs are not affected.
 */
#include <sys/param.h>
#include <sys/module.h>
#include <sys/proc.h>
#include <sys/syscall.h>
#include <sys/syscallargs.h>
#include <sys/systm.h>

#include <uvm/uvm_extern.h>

#include <compat/sunos/sunos_syscall.h>

MODULE(MODULE_CLASS_MISC, sunos_brk, "compat_sunos");

extern struct sysent sunos_sysent[];

/* The end of the break, as sys_obreak computes it. */
static vaddr_t
brk_end(struct vmspace *vm)
{
	return round_page((vaddr_t)vm->vm_daddr + ptoa(vm->vm_dsize));
}

static int
sunos_brk(struct lwp *l, const struct sys_obreak_args *uap, register_t *retval)
{
	struct vmspace *vm = l->l_proc->p_vmspace;
	vaddr_t old = brk_end(vm);
	int error;

	error = sys_obreak(l, uap, retval);
	if (error == 0 && brk_end(vm) > old)
		error = uvm_map_protect(&vm->vm_map, old, brk_end(vm),
		    UVM_PROT_ALL, false);
	return error;
}

static int
sunos_brk_modcmd(modcmd_t cmd, void *arg)
{
	switch (cmd) {
	case MODULE_CMD_INIT:
		sunos_sysent[SUNOS_SYS_break].sy_call = (sy_call_t *)sunos_brk;
		return 0;
	case MODULE_CMD_FINI:
		sunos_sysent[SUNOS_SYS_break].sy_call = (sy_call_t *)sys_obreak;
		return 0;
	default:
		return ENOTTY;
	}
}
