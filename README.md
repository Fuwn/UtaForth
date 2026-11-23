# 🌸 UtaForth

> 246-byte 16-bit Forth in pure Netwide Assembler (NASM)

## Files

- [`uta.asm`](uta.asm): Forth source (NASM, `BITS 16`, `ORG 0x100`; assembles to a DOS .COM)
- [`uta.com`](uta.com): Assembled binary
- [`run.py`](run.py): Minimal Unicorn-based 16-bit x86 emulator that loads `uta.com`, plants the PSP's `INT 20h` at address 0, and dispatches DOS INT 20h/21h/29h
- [`bf.fth`](bf.fth), [`hello.fth`](hello.fth): Sample Forth programs

Filenames are kept 8.3-compatible.

## Build & Run

```sh
brew install nasm
python3 -m venv .venv && .venv/bin/pip install unicorn
make      # uta.com
make test # Runs both sample files
.venv/bin/python3 run.py uta.com hello.fth
.venv/bin/python3 run.py uta.com bf.fth
```

## Requirements

- **DOS calls:** `INT 21h` with AH=3Fh (read) and AH=8 (key), `INT 29h` (emit), and the PSP's `INT 20h`, which the exit reaches by jumping to address 0.
- **CPU:** a 286 or later, because `sp@` relies on `push sp` pushing the old SP.
- **Entry state:** BX=0 and DF=0 at .COM entry.
- **Memory:** everything past the loaded input must read as zero, for the EOF sentinel and the dictionary-chain terminator.

## Caveats

- **Oversized input is truncated at a host-dependent point.** The input buffer is 8 KB. The read length is loaded with `mov ch, 0x20`, leaving CL at its entry value, so the accepted length is 0x2000..0x20FF bytes. Behaviour is identical for every input that fits the buffer.
- **An unknown word ends the program** rather than being skipped, because EOF is handled as an unknown word.
- **A program must not store to address 0.** The exit relies on the PSP's first two bytes still being `INT 20h`.

## Primitives

The primitives are the only words the bootstrap can't define for itself:

| Word    | Role |
| ------- | ----- |
| `@`     | Fetch |
| `!`     | Store |
| `sp@`   | Data-stack pointer |
| `rp@`   | Return-stack pointer |
| `0#`    | Non-zero flag |
| `+`     | Sum |
| `nand`  | NAND |
| `exit`  | Return from word |
| `key`   | Read key (DOS INT 21h/AH=8) |
| `emit`  | Emit character (DOS INT 29h) |
| `s@`    | State-struct pointer |
| `:`     | Parses next word, lays down a header, enters compile mode |
| `;`     | Compiles `exit`, returns to interpret mode (immediate) |

Everything else (`dup`, `drop`, `over`, `swap`, `if`/`then`, `do`/`loop`, `c@`, `type`, `."`, ...) is built up by the user's bootstrap.

## Architecture

- **Sign-bit dispatch threading.** Each compiled cell is a 16-bit address: a primitive's code sits in the image (well below 0x8000, sign clear), a colon body lives in the heap at `HEAP_BASE = 0xEA8B` and up (sign set). `NEXT = lodsw` into a dispatcher that tests the sign with a one-byte `sahf` (SF takes AH's top bit) — `jmp ax` runs a primitive, negative pushes IP and enters the body directly. The sign test stands in for a `call docol` prologue on every colon definition.
- **Cells are 2 bytes** because the bootstrap hard-codes that (`: cells lit [ 2 , ] ;`, `here @ 2 + here !`).
- **SI = Forth IP, BP = return stack, SP = data stack, AX/CX/DX/DI = scratch.** BX is permanently loaded with `state_struct` after startup, so state variables are accessed through the `state` struc's fields (`[bx + state.executing]`, `[bx + state.input_pointer]`, `[bx + state.latest]`, and `[bx + state.here]`, which encode as `[bx]`, `[bx+2]`, `[bx+4]`, and `[bx+6]`), every 2-3 bytes instead of 4-byte `[disp16]`.
- **Shared `exit`/`docol` body.** `docol` and `exit` temporarily put the return-stack pointer in SP and keep the data-stack pointer in AX, using native `push`/`pop` for the return address. They differ in one instruction (`exit` pops the next IP, `docol` pushes the old one), so `docol` is the whole shared body, falling straight into NEXT, and `exit` is three bytes of its own followed by a lone `0x84`: the opcode of `test [di+0x5694], dl`, whose operand bytes are `docol`'s first three instructions. The flags-only byte read steps over them without a jump.
- **The state struct is overlaid on the run-once startup code.** `state`'s initial bytes are `mov ch`'s immediate plus `mov dx`'s opcode (nonzero = execute mode; the first `:` word-writes state and scrubs the dirty high byte), `>in`'s initial `0xC000` *is* `mov dx`'s immediate, and the `latest`/`here` initial values are data bytes that execute harmlessly on the way into the read call — `latest` (the chain head at `0x1B0`) decodes as `mov al, 1` (AL is dead there), and `here`'s value `0xEA8B` decodes as `mov bp, dx`, initialising the return stack for free.
- **Outer interpreter <-> inner interpreter** transition: `xchg ax, si` puts the CFA in AX, SI is parked on `main_loop_cell`, and the dispatcher runs the word; its terminating `jmp NEXT` lodsw's that cell and lands back on `main_loop`. The compile path leaves through `NEXT` the same way, which lets `:` end by jumping into its `here` store instead of carrying its own. The cell itself costs nothing: it is the rel8 byte of `!`'s closing jump followed by `@`'s length byte, which happen to spell `main_loop`'s address.
- **Input** is slurped once at startup (DOS INT 21h AH=3F). The buffer (zero-initialised) doubles as its own EOF sentinel, with no EOF test in the parser: a 0 byte parses as a one-character word that no entry matches, and running off the dictionary chain exits. Unknown words take the same exit. The exit has no code of its own: the scan stops on the terminator's zero link with AX = 0, and the dispatcher's `jmp ax` jumps to address 0, the PSP's `INT 20h`.
- **Dictionary entry layout:** `link(2) | flags|length(1) | name | CFA...`. The CFA is direct code for both primitives and colons (a colon's CFA is its heap body). `latest @ 2 +` is the flags byte (bit 7 = immediate), exactly as the bootstrap expects.
- **Fused headers.** Physical block order is independent of dictionary-chain order (the `dw` links set the chain), and the `fused_header` entries exploit that: their link's low byte *is* the preceding block's last code byte (`exit`, `nand`, `emit`, `s@`, `rp@`, and `0#` each ride a `jmp` rel8 displacement, and `;` rides `parse_word`'s `ret` opcode), with only the `0x01` high byte actually emitted. Each fusion pins the chain successor to a fixed `0x01xx` address, so the blocks are arranged by a constraint solve; the `pin` lines at the end of the source assert every placement at assembly time. The closing jumps of `key`, `rp@`, `sp@`, and `!` deliberately target another identical closing jump instead of `pushax`/`NEXT` itself: the jump costs the same two bytes, but its displacement takes a different value, which is what makes the fusions fit, at the price of one extra jump when those words run. The chain terminator is fused too: `@`'s link field overlaps `!`'s closing jump (`EB 10`), a "link" pointing at never-written zero memory that reads as length 0 and link 0.
- **`pushax` tail and fall-through chain.** `0#`, `+`, `nand`, and `key` all end by pushing AX; they share one `pushax:` block that jumps to NEXT (the shared `exit`/`docol` body is what falls through into NEXT), `+`'s code falls straight into `pushax`, and `!` falls into `@`'s fused jump.

## Notes on the Test Files

`bf.fth` and `hello.fth` are adapted from the [milliForth](https://github.com/fuzzballcat/milliForth) samples. `hello.fth` prints `hello, world`. `bf.fth` runs an embedded Brainfuck "Hello, World!".

`runbf` differs from the original in how it reads the program text: it indexes into the address `parse` returns (`over parse_index @ + c@`). The original read `parse_index @ c@`, treating a 0-based offset as an absolute address, which only works where the input buffer sits at low memory. UtaForth's is at `0xC000`, so the original prints nothing here.

## Licence

This project is licensed under the [MIT License](LICENSE).
