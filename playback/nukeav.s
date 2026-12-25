# SPDX-License-Identifier: GPL-3.0-or-later
# NukeAV v5.1.4 Windows x64 only. Enter import_image_shared after the
# pointer and stream checks. Preserve the request and replay displaced
# instructions on a miss. The original epilogue releases the saved registers.
.intel_syntax noprefix
.text
.global start
start:
 mov rsi,rdx
 mov rbx,rcx
 cmp dword ptr [rsi+0x3c],0x61726762
 jne fallback
load:
 lea rcx,[rip+dllname]
 call [rip+GetModuleHandleA]
 test rax,rax
 jne loaded
 lea rcx,[rip+dllname]
 xor edx,edx
 mov r8d,0x800
 call [rip+LoadLibraryExA]
 test rax,rax
 je fallback
loaded:
 mov rcx,rax
 lea rdx,[rip+function]
 call [rip+GetProcAddress]
 test rax,rax
 je fallback
 mov rcx,rbx
 xor r8d,r8d
 test rsi,rsi
 jz prime
 mov rcx,[rbx+0x18]
 mov rcx,[rcx+0x18]
 mov r8d,[rbx+0xe0]
prime:
 mov r9,rcx
 mov rcx,[rcx+0x58]
 mov rdx,rsi
 call rax
 test eax,eax
 jne fallback
 jmp 0x25b33
fallback:
 test rsi,rsi
 jz opened
 mov rcx,rbx
 mov rdx,rsi
 mov eax,[rdx+0x58]
 jmp 0x2456e
opened:
 add rsp,0x20
 pop rbx
 pop rsi
 jmp resume_open
dllname: .asciz "prnux-video.dll"
function: .asciz "Read"
query: .asciz "Active"

# aiInitiateAsyncRead may skip a redundant CPU request only if the decoder
# has delivered a frame from this specific AVFormatContext. GetFrame remains
# authoritative, including on seeks and if native decoding fails.
.section .hint,"ax"
 lea rcx,[rip+dllname]
 call [rip+GetModuleHandleA]
 test rax,rax
 jz stock
 mov rcx,rax
 lea rdx,[rip+query]
 call [rip+GetProcAddress]
 test rax,rax
 jz stock
 mov rcx,[r15+0x10]
 mov rcx,[rcx+0x28]
 mov rcx,[rcx+0x18]
 call rax
 test eax,eax
 jnz 0x38e51
stock:
 jmp 0x38e58
resume_open:
 mov rdx,[rbp+0x160]
 jmp 0x4d3bb


# Open the independent reader before the first timed request. Supply
# a null image as the warm-up signal and resume the stock open path.
.text
on_open:
 push rsi
 push rbx
 sub rsp,0x20
 mov rbx,[rbp+0x238]
 xor esi,esi
 jmp load
