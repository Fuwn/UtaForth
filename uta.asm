BITS 16
ORG 0x100

F_IMMEDIATE             equ 0x80
INPUT_BUFFER            equ 0xC000
INPUT_BUFFER_SIZE       equ 0x2000
DOS_FAST_CONSOLE_OUTPUT equ 0x29
IMAGE_ADDRESS_HIGH_BYTE equ 0x01
RET_OPCODE              equ 0xC3
MOV_AL_IMMEDIATE_OPCODE equ 0xB0
TEST_RM8_R8_OPCODE      equ 0x84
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
  dw header_plus
start.here:
  dw HEAP_BASE
  int 0x21

  mov bx, state_struct

main_loop:
  call parse_word

  push word [bx + state.latest]
.scan:
  pop si
  lodsw
  test ax, ax
  jz exit_through_psp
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

compile_and_next:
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

fused_header header_semi
  db F_IMMEDIATE|1, ';'
cfa_semi:
  mov al, cfa_exit
  inc byte [bx + state.executing]
  jmp compile_and_next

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

header_colon:
  dw header_rpat
  db 1, ':'
cfa_colon:
  call parse_word
  mov di, [bx + state.here]
  mov ax, di
  xchg ax, [bx + state.latest]
  stosw
  mov al, cl
  stosb

  push si
  mov si, dx
  rep movsb
  pop si

  mov [bx + state.executing], cx
  jmp store_here

fused_header header_nand
  db 4, 'nand'
cfa_nand:
  pop ax
  pop di
  and ax, di
  not ax
nand_closing_jump:
  jmp pushax

header_store:
  dw header_exit
  db 1, '!'
cfa_store:
  pop di
  pop word [di]

header_at:
  jmp pushax_closing_jump
  db 1, '@'
cfa_at:
  pop di
  push word [di]
at_closing_jump:
  jmp NEXT

main_loop_cell equ header_at + 1

header_plus:
  dw header_semi
  db 1, '+'
cfa_plus:
  pop ax
  pop di
  add ax, di

pushax:
  push ax
pushax_closing_jump:
  jmp NEXT

header_spat:
  dw header_nand
  db 3, 'sp@'
cfa_spat:
  push sp ; 286+ pushes old SP
  jmp at_closing_jump

fused_header header_emit
  db 4, 'emit'
cfa_emit:
  pop ax
  int DOS_FAST_CONSOLE_OUTPUT
  jmp NEXT

fused_header header_sat
  db 2, 's@'
cfa_sat:
  push bx
  jmp NEXT

header_key:
  dw header_colon
  db 3, 'key'
cfa_key:
  mov ah, 8
  int 0x21
  cbw
  jmp nand_closing_jump

fused_header header_rpat
  db 3, 'rp@'
cfa_rpat:
  push bp
  jmp pushax_closing_jump

fused_header header_zhash
  db 2, '0#'
cfa_zhash:
  pop ax
  neg ax
  sbb ax, ax
  jmp pushax

%macro pin 2
  %if (%1) != (%2)
    %error pin %1 moved
  %endif
%endmacro

pin main_loop - start, 0x10
pin pushax_closing_jump - (header_at + 2), main_loop - start
pin header_plus - start, MOV_AL_IMMEDIATE_OPCODE
pin header_emit - start, RET_OPCODE
pin header_key - start, (compile_and_next - header_exit - 1) & 0xFF
pin header_at - start, (store_here - header_nand - 1) & 0xFF
pin header_zhash - start, (at_closing_jump - header_emit - 1) & 0xFF
pin header_store - start, (NEXT - header_sat - 1) & 0xFF
pin header_spat - start, (nand_closing_jump - header_rpat - 1) & 0xFF
pin header_sat - start, (pushax_closing_jump - header_zhash - 1) & 0xFF
pin (cfa_exit - start) >> 8, (cfa_semi - start) >> 8
pin start.latest - state_struct, state.latest
pin start.here - state_struct, state.here
pin docol.shared_with_exit - docol, MODRM_DISP16_SIZE
pin HEAP_BASE >> 15, 1
pin HEAP_BASE >= INPUT_BUFFER + INPUT_BUFFER_SIZE, 1
