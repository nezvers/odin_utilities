// Shims for the C vararg procs of the mock host on macOS arm64 (see mock_va.odin).
//
// Apple's arm64 calling convention puts every variadic argument on the stack, in 8 byte slots, even when registers are free (the
// standard arm64 convention uses registers, Apple's does not). Odin cannot define a vararg proc, so each vararg proc of the suites is
// this shim: it leaves the fixed arguments in their registers, adds the address of the first stack slot (the stack pointer on entry,
// nothing is pushed here) as one more fixed argument in the next free integer register, and jumps to an Odin proc that takes the
// fixed arguments and that pointer. A tail jump: the link register is untouched, the Odin proc returns to the real caller.
//
// Assembled by the Odin compiler itself (a foreign import of a .s file goes through clang, which Odin already uses to link on macOS).
// Mach-O symbols carry a leading underscore.

    .text
    .p2align 2

// paramGetValue(param, ...): one fixed integer argument (x0), the pointer goes in x1.
    .globl _ofx_va_param_get
_ofx_va_param_get:
    mov x1, sp
    b _ofx_va_target_param_get

// paramGetValueAtTime: fixed (param, time as a double in d0), the pointer goes in x1.
    .globl _ofx_va_param_get_at_time
_ofx_va_param_get_at_time:
    mov x1, sp
    b _ofx_va_target_param_get_at_time

    .globl _ofx_va_param_derivative
_ofx_va_param_derivative:
    mov x1, sp
    b _ofx_va_target_param_derivative

// paramGetIntegral(param, time1, time2, ...): d0 and d1 are the times, the pointer goes in x1.
    .globl _ofx_va_param_integral
_ofx_va_param_integral:
    mov x1, sp
    b _ofx_va_target_param_integral

// paramSetValue(param, ...) and paramSetValueAtTime(param, time, ...) follow.
    .globl _ofx_va_param_set
_ofx_va_param_set:
    mov x1, sp
    b _ofx_va_target_param_set

    .globl _ofx_va_param_set_at_time
_ofx_va_param_set_at_time:
    mov x1, sp
    b _ofx_va_target_param_set_at_time

// message(handle, type, id, format, ...): four fixed integer arguments (x0 to x3), the pointer goes in x4.
    .globl _ofx_va_message
_ofx_va_message:
    mov x4, sp
    b _ofx_va_target_message
