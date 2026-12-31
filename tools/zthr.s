/* tools/zthr.s: clone trampoline for the freestanding thread blob.
   SysV args: rdi=flags, rsi=stack_top, rdx=parent_tid, rcx=child_tid,
               r8=tls, r9=fn, 8(%rsp)=arg.
   The child starts on the fresh stack with rsp = rsi; we stash fn at
   stack_top-16 and arg at stack_top-8, then set the child stack to
   stack_top-16, so at child entry 0(%rsp)=fn and 8(%rsp)=arg.
   Child: pop fn, pop arg, call fn(arg); fn returns -> exit(0). */
    .text
    .globl zthr_clone
zthr_clone:
    mov    8(%rsp), %rax
    mov    %rax, -8(%rsi)
    mov    %r9, -16(%rsi)
    sub    $16, %rsi
    mov    %rcx, %r10
    mov    $56, %eax
    syscall
    test   %rax, %rax
    jns    .Lchild
    ret
.Lchild:
    pop    %r11
    pop    %rdi
    call   *%r11
    mov    $60, %eax
    xor    %edi, %edi
    syscall
    .section .note.GNU-stack,"",@progbits
