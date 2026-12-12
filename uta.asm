BITS 16
ORG 0x100

F_IMMEDIATE             equ 0x80
INPUT_BUFFER            equ 0xC000
INPUT_BUFFER_SIZE       equ 0x2000
DOS_FAST_CONSOLE_OUTPUT equ 0x29
IMAGE_ADDRESS_HIGH_BYTE equ 0x01
JMP_AX_MODRM            equ 0xE0
TEST_RM8_R8_OPCODE      equ 0x84
TEST_AX_IMM16_OPCODE    equ 0xA9
XOR_AL_IMM8_OPCODE      equ 0x34
JZ_OPCODE               equ 0x74
CLC_OPCODE              equ 0xF8
STC_OPCODE              equ 0xF9
XCHG_RM16_R16_OPCODE    equ 0x87
MODRM_DISP16_SIZE       equ 3
MOV_BP_DX_MACHINE_CODE  equ 0xEA8B
HEAP_BASE               equ MOV_BP_DX_MACHINE_CODE

struc state
  .executing     resw 1
  .input_pointer resw 1
  .latest        resw 1
  .here          resw 1
endstruc

%macro fused_header 1
%1 equ $ - 1
  db IMAGE_ADDRESS_HIGH_BYTE
%endmacro

start:
  mov ah, 0x3F
  mov ch, INPUT_BUFFER_SIZE >> 8
state_struct equ $ - 1
  mov dx, INPUT_BUFFER
start.latest:
  dw header_semi
start.here:
  dw HEAP_BASE
  int 0x21

main_loop:
  mov bx, state_struct
  call parse_outer_via_stc

  push word [bx + state.latest]
.scan:
  pop si
  lodsw
  ; SAHF sets CF for 0x01xx and 0x0DEB, ZF for the heap, and neither for zero.
  sahf
  ja exit_through_psp
  push ax
  lodsb
  xor al, cl
  test al, 0x7F
  jne .scan

  push cx
  mov di, dx
  repe cmpsb
  pop cx
  jne .scan

found:
  pop di
  or al, [bx + state.executing]
  xchg ax, si
  mov si, main_loop_cell
  jnz dispatch

compile_through_semi_header:
header_semi equ compile_through_semi_header
  dw header_rpat
  db F_IMMEDIATE|1, ';'
cfa_semi:
  mov [bx + state.executing], ah
  xlatb

compile_and_next:
exit_cfa_low_byte equ compile_and_next
  xchg di, [bx + state.here]
  stosw
  jmp store_here

header_sat:
  dw header_plus
  db 2, 's@'
cfa_sat:
  push bx

next_through_spat_header:
header_spat equ next_through_spat_header
  dw header_emit
  db 3, 'sp@'
cfa_spat:
  push sp ; The 286 and later CPUs push the old SP.
  jmp at_closing_jump

fused_header header_colon
  db 1, ':'
cfa_colon:
  call parse_with_carry_set
  mov di, [bx + state.here]
  mov ax, di
  xchg ax, [bx + state.latest]
  stosw
  mov al, cl
  stosb

  xchg ax, dx
  xchg ax, si
  rep movsb
  xchg ax, si

  mov [bx + state.executing], cx

store_here:
  mov [bx + state.here], di

header_store:
  jmp NEXT
  db 1, '!'
cfa_store:
  pop di
  pop word [di]
store_closing_jump:
  jmp at_closing_jump

main_loop_cell equ header_store + 1

fused_header header_rpat
  db 3, 'rp@'
cfa_rpat:
  push bp

NEXT:
  lodsw
dispatch:
  sahf
  js docol
  jmp ax

; DOS keeps `int 20h` at address 0, the start of the PSP.
exit_through_psp equ dispatch

fused_header header_exit
  db 4, 'exit'
cfa_exit:
  xchg ax, bp
  xchg ax, sp
  pop bp
  db TEST_RM8_R8_OPCODE
docol:
  xchg ax, bp
  xchg ax, sp
  push si
.shared_with_exit:
  xchg ax, sp
  xchg ax, bp
  xchg ax, si
  jmp next_through_spat_header

fused_header header_plus
  db 1, '+'
cfa_plus:
  pop ax
  pop di
  add ax, di
  jmp key_closing_jump

fused_header header_nand
  db 4, 'nand'
cfa_nand:
  pop ax
  pop di
  and ax, di
  not ax
  jmp key_closing_jump

fused_header header_emit
  db 4, 'emit'
cfa_emit:
  pop ax
  int DOS_FAST_CONSOLE_OUTPUT
  jmp store_closing_jump

fused_header header_at
  db 1, '@'
cfa_at:
  pop di
  mov ax, [di]

pushax:
  push ax
at_closing_jump:
  jmp NEXT

header_zhash:
  dw header_exit
  db 2, '0#'
cfa_zhash:
  pop ax
  neg ax

  ; SALC fills AL from carry so 0# can share CBW with key.
  salc
  jmp sign_extend

parse_start:
  xor cx, cx
.skip:
  mov dx, si
  lodsb
  dec ax
  cmp al, ' '
  jb .skip

.scan_via_clc equ $ - 1
  inc cx
  lodsb
  add al, -(' ' + 1)
  jc .scan_via_clc

parse_outer_via_stc equ $ - 1
  dec si

parse_with_carry_set:
  xchg si, [bx + state.input_pointer]
  jc parse_start
  ret

header_key:
  dw header_nand
  db 3, 'key'
cfa_key:
  mov ah, 8
  int 0x21

sign_extend:
  cbw
key_closing_jump:
  jmp pushax

%macro pin 2
  %if (%1) != (%2)
    %error pin %1 moved
  %endif
%endmacro

pin main_loop - start, 0x0D
pin NEXT - (header_store + 2), main_loop - start
pin header_semi - start, XOR_AL_IMM8_OPCODE
pin header_rpat - start, JZ_OPCODE
pin cfa_exit - start, XCHG_RM16_R16_OPCODE
pin exit_cfa_low_byte - state_struct, cfa_semi - start
pin (parse_start.skip - parse_start.scan_via_clc - 1) & 0xFF, CLC_OPCODE
pin (parse_start.scan_via_clc - parse_outer_via_stc - 1) & 0xFF, STC_OPCODE
pin header_emit - start, TEST_AX_IMM16_OPCODE
pin at_closing_jump - (cfa_spat - 1), 'p'
pin header_store - start, at_closing_jump - header_colon - 1
pin header_spat - start, at_closing_jump - header_rpat - 1
pin header_key - start, JMP_AX_MODRM
pin header_at - start, (next_through_spat_header - header_plus - 1) & 0xFF
pin header_colon - start, key_closing_jump - header_nand - 1
pin header_sat - start, key_closing_jump - header_emit - 1
pin header_zhash - start, (store_closing_jump - header_at - 1) & 0xFF
pin (cfa_exit - start) >> 8, (cfa_semi - start) >> 8
pin start.latest - state_struct, state.latest
pin start.here - state_struct, state.here
pin docol.shared_with_exit - docol, MODRM_DISP16_SIZE
pin HEAP_BASE >> 14, 3
pin HEAP_BASE >= INPUT_BUFFER + INPUT_BUFFER_SIZE, 1
