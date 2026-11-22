; UtaForth - 16-bit direct-threaded Forth as a DOS .COM file
;
; Build: nasm -f bin uta.asm -o uta.com
; Run:   python3 run.py uta.com bf.fth
;
; Register convention while Forth is executing:
;   SI             = Forth IP (next compiled cell)
;   SP             = data stack
;   BP             = return stack
;   AX/CX/DX/DI    = scratch (BX permanently holds the state pointer)
;
; The outer interpreter (between Forth dispatches) freely uses CALL/RET
; on SP because pushes are always balanced by pops, leaving the user's
; data stack contents undisturbed.
;
; Memory layout: input buffer at 0xC000 is read once at startup;
; BP starts there too, so the return stack grows below the input buffer;
; the heap grows up from HEAP_BASE = 0xEA8B, ABOVE the buffer end
; (0xE000), toward the data stack descending from 0xFFFE; whatever bytes
; the OS doesn't fill stay zero (Unicorn/freshly-booted DOS behavior),
; so a 0 byte serves as the EOF sentinel, and we never store/read a
; length. The parser has no EOF test of its own: the sentinel parses as
; a one-character word that no dictionary entry matches, and an unknown
; word ends the program (see parse_word). The exit itself is a jump to
; address 0, where DOS keeps `int 20h` at the start of the PSP.
;
; The read length is loaded with `mov ch, 0x20`, leaving CL whatever it
; was at process entry, so the startup read accepts 0x2000..0x20FF
; bytes.  Behavior is identical to a fixed 0x2000 read for every input
; up to the documented 8KB buffer; only where an oversized input gets
; truncated can vary with the host's entry CL.  This costs one byte
; less than `mov cx, 0x2000`.
;
; The state struct (s@ returns its address) is overlaid on the run-once
; startup code; see the comments at `start`. Layout, hard-coded by the
; .fth bootstrap:
;   +0 state  (0=compile, nonzero=execute)
;   +2 >in    (pointer into input buffer)
;   +4 latest (most-recent dictionary entry)
;   +6 here   (next free byte)

BITS 16
ORG 0x100

F_IMMEDIATE       equ 0x80
INPUT_BUFFER      equ 0xC000
INPUT_BUFFER_SIZE equ 0x2000
; Sign bit set, so the dispatcher can tell colon bodies from primitives.
; 0x8B 0xEA is also the encoding of `mov bp, dx`: the s_here data bytes
; below double as that instruction, which is why no explicit mov exists.
HEAP_BASE         equ 0xEA8B

start:
  ; The state struct's eight bytes are carved out of the run-once startup
  ; instructions: state overlays [0x20][0xBA] (mov ch's immediate + mov
  ; dx's opcode), >in overlays mov dx's 0xC000 immediate, and latest+here
  ; are literal data that execute as live code: header_zhash, the chain
  ; head, is pinned at 0x1A8, so the latest bytes A8 01 decode as the
  ; flags-only `test al, 1`, and the HEAP_BASE bytes 8B EA decode as
  ; `mov bp, dx` -- the return-stack init rides for free inside the
  ; struct.
  ; Initial state is 0xBA20 -- nonzero = execute mode, per contract; the
  ; first `:` word-writes state (mov [bx], cx) and cleans the high byte.
  mov ah, 0x3F
  mov ch, INPUT_BUFFER_SIZE >> 8
state_struct equ $ - 1
  mov dx, INPUT_BUFFER
  dw header_zhash ; s_latest; executes as test al, 1 (flags only)
  dw HEAP_BASE    ; s_here = 0xEA8B; executes as mov bp, dx
  int 0x21

  mov bx, state_struct

; Startup falls straight into main_loop, which lands on 0x110, matching
; the terminator's fused jmp rel8 (see main_loop_cell below).
main_loop:
  call parse_word

  ; Walk the dictionary chain. lodsw fetches each candidate's link (AX is
  ; dead here; DF=0) and leaves SI on the flags byte; the link is pushed
  ; before the length test, so both miss paths share one pop straight into
  ; DI and loop, and a match pops it as a dead value. lodsb then fetches
  ; flags|length and leaves SI on the name for cmpsb (clobbering SI here is
  ; fine: parse_word self-heals it via the xchg with >in). A name match
  ; falls through to found.
  ;
  ; Only the zero-memory pseudo-entry past '@' has a zero link (see
  ; header_at), so a zero link means the word is unknown or the input hit
  ; EOF (see parse_word). AX is then 0 and the dispatcher's `jmp ax` jumps
  ; to address 0: the PSP's `int 20h`, a clean DOS exit with no exit code
  ; of our own.
  mov di, [bx+4]
.scan:
  mov si, di
  lodsw
  test ax, ax
  jz dispatch
  push ax
  lodsb
  xor al, cl
  test al, 0x7F
  jne .miss

  push cx
  mov di, dx
  repe cmpsb
  pop cx
.miss:
  pop di
  jne .scan

found:
  ; SI = CFA (cmpsb advanced past the matched name). The shared xchg
  ; (AX<->SI, so AX=CFA) and the SI reload sit above the branch; neither
  ; touches flags, so jnz still tests the or result. Both paths leave
  ; through NEXT with SI on main_loop_cell, which brings them back to
  ; main_loop.
  or al, [bx]
  xchg ax, si
  mov si, main_loop_cell
  jnz dispatch

; Compiles AX. Because it ends in NEXT rather than falling into
; main_loop, `:` can share its tail (store_here) and still return to a
; colon definition that called it.
compile_and_loop:
  mov di, [bx+6]
  stosw
store_here:
  mov [bx+6], di
  jmp NEXT

; Dictionary entry layout:
;   +0        link         (2 bytes)
;   +2        flags|length (1 byte; bit 7 = immediate)
;   +3        name         (length bytes)
;   +3+length CFA          (direct code; a colon's CFA is its body itself)
;
; Physical order is independent of chain order (set by the dw links).
; A fused header's link low byte is the last byte of the block before it,
; so only the 0x01 high byte is emitted and its chain successor must sit
; at 0x100 + that byte. Pinned placements (asserted by the pin lines at
; the end of the file):
;  - header_at's fused `jmp NEXT` must assemble with rel8 0x10 so that
;    rel8 plus '@''s length byte 0x01 right after it read as the word
;    0x0110 = main_loop; main_loop_cell equ header_at+1 names that pair.
;    Both bytes are immutable at runtime.
;  - header_zhash, the chain head (s_latest), must land at 0x1A8 so the
;    overlaid latest field in the startup executes as a flags-only
;    `test al, 1` (see start).
;  - header_key rides store_here's `jmp NEXT` rel8 (0x5B): its successor
;    header_colon must land at 0x15B.
;  - header_store rides cfa_semi's `jmp compile_and_loop` rel8 (0xB4):
;    its successor header_nand must land at 0x1B4.
;  - header_zhash rides cfa_spat's `jmp NEXT` rel8 (0xF1): its successor
;    header_rpat must land at 0x1F1.
;  - header_emit rides cfa_exit's `jmp restore_stacks` rel8 (0x88): its
;    successor header_at must land at 0x188.
;  - header_rpat rides parse_word's ret (0xC3): its successor header_exit
;    must land at 0x1C3.
;  - cfa_exit (0x1CA) shares cfa_semi's 0x1xx page for the mov al trick.
;  - dispatch must stay in rel8 range of the scan's jz.

; Fused link: low byte is store_here's jmp NEXT rel8 above (0x5B)
; pointing at ':', high byte is the emitted 0x01.
header_key equ $ - 1
  db 0x01
  db 3, 'key'
cfa_key:
  mov ah, 8
  int 0x21
  cbw
  jmp pushax

header_sat:
  dw header_semi
  db 2, 's@'
cfa_sat:
  push bx
  jmp NEXT

; Both paths use SP for the return-stack access while AX holds the data-stack
; pointer. The shared tail restores SP and puts the updated return pointer in BP.
docol:
  xchg ax, si
  xchg ax, bp
  xchg ax, sp
  push bp

restore_stacks:
  xchg ax, sp
  xchg ax, bp
  jmp NEXT

header_colon:
  dw header_sat
  db 1, ':'
cfa_colon:
  call parse_word
  mov di, [bx+6]
  mov ax, di
  xchg ax, [bx+4]
  stosw
  mov al, cl
  stosb

  push si
  mov si, dx
  rep movsb
  pop si

  mov [bx], cx ; CX is 0 after rep movsb -> compile mode (word write
               ; also scrubs the startup-dirty high byte of state)
  jmp store_here

header_semi:
  dw header_store
  db F_IMMEDIATE|1, ';'
cfa_semi:
  mov al, cfa_exit ; low byte only (B0 CA); AH is already cfa_semi's
                   ; 0x01 page from the dispatch `jmp ax`
  inc byte [bx] ; the ; word is only legal in compile mode (state=0 -> 1)
  jmp compile_and_loop

; Fused link: low byte is cfa_semi's jmp compile_and_loop rel8 above
; (0xB4) pointing at nand, high byte is the emitted 0x01.
header_store equ $ - 1
  db 0x01
  db 1, '!'
cfa_store:
  pop di
  pop word [di]

; The '@' entry terminates the dictionary chain, and its 2-byte link
; field physically overlaps cfa_store's trailing `jmp NEXT` (bytes
; EB 10, read as a link of 0x10EB). That address lies between the
; program image and the return stack's reach, memory nothing ever
; writes, so the flags byte there is 0 (never matches a 1..127-length
; word) and its own link reads as 0, which is what ends the scan.
header_at:
  jmp NEXT
  db 1, '@'
cfa_at:
  pop di
  push word [di]
  jmp NEXT

; store's jmp rel8 (0x10) and '@''s length byte (0x01) read as the word
; 0x0110 = main_loop, so NEXT returns the interpreter to the main loop
; without a dedicated `dw main_loop` cell.
main_loop_cell equ header_at + 1

; + ends the gap before pushax: its code falls straight into pushax,
; which pushes the result -- the trailing `jmp pushax` is saved.
header_plus:
  dw header_spat
  db 1, '+'
cfa_plus:
  pop ax
  pop di
  add ax, di

; cfa_plus and NEXT are a fall-through chain: cfa_plus drops into
; pushax, pushax drops into NEXT.
;
; Threading: a compiled cell is either a primitive's code address (below
; 0x8000, sign clear) or a colon body in the heap (HEAP_BASE and up, sign
; set), so the dispatcher's sign test replaces both docol and the per-word
; `call docol` prologue. sahf copies AH's top bit into SF, which is the
; cell's sign, one byte cheaper than `or ax, ax`.
pushax:
  push ax
NEXT:
  lodsw
dispatch:
  sahf
  js docol
  jmp ax

header_spat:
  dw header_emit
  db 3, 'sp@'
cfa_spat:
  push sp ; 286+ pushes old SP
  jmp NEXT

; The chain head, pinned at 0x1A8 (see start). Fused link: low byte is
; cfa_spat's jmp NEXT rel8 above (0xF1) pointing at rp@, high byte is
; the emitted 0x01.
header_zhash equ $ - 1
  db 0x01
  db 2, '0#'
cfa_zhash:
  pop ax
  neg ax
  sbb ax, ax
  jmp pushax

header_nand:
  dw header_plus
  db 4, 'nand'
cfa_nand:
  pop ax
  pop di
  and ax, di
  not ax
  jmp pushax

header_exit:
  dw header_key
  db 4, 'exit'
cfa_exit:
  xchg ax, bp
  xchg ax, sp
  pop si
  jmp restore_stacks

; Fused link: low byte is cfa_exit's jmp restore_stacks rel8 above
; (0x88) pointing at '@', high byte is the emitted 0x01.
header_emit equ $ - 1
  db 0x01
  db 4, 'emit'
cfa_emit:
  pop ax
  int 0x29 ; DOS fast console output (AL -> stdout)
  jmp NEXT

; Returns: DX = name address, CX = length. There is no EOF test: dec ax
; maps the 0 sentinel to 0xFF, so only 1..' ' count as blanks and the
; sentinel parses as a one-character word. No entry is named that, so
; the dictionary scan runs off the chain and exits.
parse_word:
  xchg si, [bx+2]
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
  xchg si, [bx+2]

; header_rpat starts ON parse_word's ret: the 0xC3 ret byte doubles as
; the low byte of rp@'s link field, so with the emitted 0x01 the link
; reads C3 01 = 0x01C3 = header_exit. The ret still executes normally;
; the scan only ever reads it as data.
header_rpat:
  ret
  db 0x01 ; link high byte; with the ret it spells dw header_exit
  db 3, 'rp@'
cfa_rpat:
  push bp
  jmp NEXT

; The pins above, checked at assembly time.
%macro pin 2
  %if (%1) != (%2)
    %error pin %1 moved
  %endif
%endmacro

pin main_loop - start, 0x10
pin NEXT - (header_at + 2), main_loop - start
pin header_zhash - start, 0xA8
pin header_colon - start, (NEXT - header_key - 1) & 0xFF
pin header_nand - start, (compile_and_loop - header_store - 1) & 0xFF
pin header_rpat - start, (NEXT - header_zhash - 1) & 0xFF
pin header_at - start, (restore_stacks - header_emit - 1) & 0xFF
pin header_exit - start, 0xC3
pin (cfa_exit - start) >> 8, (cfa_semi - start) >> 8
