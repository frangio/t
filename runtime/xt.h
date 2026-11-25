/*
 * The T executable in memory. t.ld places xt's text and data where SunOS
 * loaded them; xt.ld, generated from the file by tools/aout.py, supplies
 * the addresses of the symbols below.
 */
#ifndef XT_H
#define XT_H

struct link_dynamic;

extern char xt_image[];                 /* start of text (the a.out header) */
extern struct link_dynamic xt_dynamic;  /* __DYNAMIC: what ld.so read */
extern char **xt_environ;               /* _environ */
int xt_main(int argc, char **argv, char **envp); /* _main */

/* Point xt's references to SunOS libc at this runtime (link.c). */
void xt_link(void);

#endif
