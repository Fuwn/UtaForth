BITS 16
ORG 0x100

F_IMMEDIATE             equ 0x80
INPUT_BUFFER            equ 0xC000
INPUT_BUFFER_SIZE       equ 0x2000
DOS_FAST_CONSOLE_OUTPUT equ 0x29
IMAGE_ADDRESS_HIGH_BYTE equ 0x01
RET_OPCODE              equ 0xC3
JMP_AX_MODRM            equ 0xE0
TEST_RM8_R8_OPCODE      equ 0x84
TEST_AX_IMM16_OPCODE    equ 0xA9
MOV_R16_RM16_OPCODE     equ 0x8B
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
  dw header_exit
start.here:
  dw HEAP_BASE
  int 0x21

main_loop:
  mov bx, state_struct
  call parse_word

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

compile_through_semi:
header_semi equ compile_through_semi
  dw header_plus
  db F_IMMEDIATE|1, ';'
cfa_semi:
  mov [bx + state.executing], ah
  xlatb

compile_and_next:
exit_cfa_low_byte equ compile_and_next
  mov di, [bx + state.here]
  stosw
store_here:
  mov [bx + state.here], di
  jmp NEXT

parse_word:
  xchg si, [bx + state.input_pointer]
  xor cx, cx
.skip:
  mov dx, si
  lodsb
  dec ax
  cmp al, ' '
  jb .skip
.scan:
  inc cx
  lodsb
  cmp al, ' '
  ja .scan
  dec si
.done:
  xchg si, [bx + state.input_pointer]
  ret

fused_header header_colon
  db 1, ':'
cfa_colon:
  call parse_word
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
  jmp store_here

header_key:
  dw header_spat
  db 3, 'key'
cfa_key:
  mov ah, 8
  int 0x21
  cbw

pushax:
  push ax
pushax_closing_jump:
  jmp header_at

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

NEXT:
  lodsw
dispatch:
  sahf
  js docol
  jmp ax

; DOS keeps `int 20h` at address 0, the start of the PSP.
exit_through_psp equ dispatch

fused_header header_nand
  db 4, 'nand'
cfa_nand:
  pop ax
  pop di
  and ax, di
  not ax
  jmp pushax

header_plus:
  dw header_rpat
  db 1, '+'
cfa_plus:
  pop ax
  pop di
  add ax, di
  jmp pushax

fused_header header_spat
  db 3, 'sp@'
cfa_spat:
  push sp ; 286+ pushes old SP
  jmp rpat_closing_jump

fused_header header_store
  db 1, '!'
cfa_store:
  pop di
  pop word [di]
  jmp NEXT

header_zhash:
  dw header_key
  db 2, '0#'
cfa_zhash:
  pop ax
  neg ax
  sbb ax, ax
  jmp pushax

header_emit:
  dw header_sat
  db 4, 'emit'
cfa_emit:
  pop ax
  int DOS_FAST_CONSOLE_OUTPUT
  jmp NEXT

fused_header header_sat
  db 2, 's@'
cfa_sat:
  push bx

header_at:
  jmp rpat_closing_jump
  db 1, '@'
cfa_at:
  pop di
  push word [di]
  jmp pushax_closing_jump

main_loop_cell equ header_at + 1

fused_header header_rpat
  db 3, 'rp@'
cfa_rpat:
  push bp
rpat_closing_jump:
  jmp NEXT

%macro pin 2
  %if (%1) != (%2)
    %error pin %1 moved
  %endif
%endmacro

pin main_loop - start, 0x0D
pin rpat_closing_jump - (header_at + 2), main_loop - start
pin header_exit - start, TEST_RM8_R8_OPCODE
pin header_plus - start, TEST_AX_IMM16_OPCODE
pin cfa_exit - start, MOV_R16_RM16_OPCODE
pin exit_cfa_low_byte - cfa_semi, state_struct - start
pin header_zhash - start, RET_OPCODE
pin header_colon - start, header_at - header_exit - 1
pin header_at - start, JMP_AX_MODRM
pin header_emit - start, (pushax - header_spat - 1) & 0xFF
pin header_semi - start, rpat_closing_jump - header_store - 1
pin header_store - start, (NEXT - header_sat - 1) & 0xFF
pin header_nand - start, (pushax_closing_jump - header_rpat - 1) & 0xFF
pin (cfa_exit - start) >> 8, (cfa_semi - start) >> 8
pin start.latest - state_struct, state.latest
pin start.here - state_struct, state.here
pin docol.shared_with_exit - docol, MODRM_DISP16_SIZE
pin HEAP_BASE >> 14, 3
pin HEAP_BASE >= INPUT_BUFFER + INPUT_BUFFER_SIZE, 1
