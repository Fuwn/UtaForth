# 🌸 UtaForth

> 246-byte 16-bit Forth in pure Netwide Assembler (NASM)

## Files

- [`uta.asm`](uta.asm) is the Forth source. NASM assembles it with `BITS 16` and `ORG 0x100` into a DOS .COM file.
- [`uta.com`](uta.com) is the assembled binary.
- [`run.py`](run.py) is a 16-bit x86 emulator built on Unicorn. It loads `uta.com`, plants the PSP's `INT 20h` at address 0, and handles DOS INT 20h, 21h, and 29h.
- [`bf.fth`](bf.fth) and [`hello.fth`](hello.fth) are sample Forth programs.

The program filenames fit the DOS 8.3 format.

## Build and Run

```sh
brew install nasm
python3 -m venv .venv && .venv/bin/pip install unicorn
make      # Builds uta.com
make test # Runs both sample files
.venv/bin/python3 run.py uta.com hello.fth
.venv/bin/python3 run.py uta.com bf.fth
```

## Requirements

- DOS must provide `INT 21h` function 3Fh to read input, `INT 21h` function 8 to read a key, `INT 29h` to write a character, and `INT 20h` at the start of the PSP. The program exits by jumping to address 0, where that `INT 20h` sits.
- The CPU must be a 286 or later, because `sp@` relies on `push sp` pushing the old SP.
- BX and DF must both be 0 at .COM entry.
- Memory past the loaded input must read as zero. The parser treats a zero byte as the end of input, and the dictionary chain ends in zero memory.

## Caveats

- **The cut-off for oversized input depends on the host.** The startup code loads only CH, with `mov ch, 0x20`, and keeps whatever CL held at entry. The read therefore accepts between 0x2000 and 0x20FF bytes. Input that fits the 8 KB buffer behaves the same on every host.
- **An unknown word ends the program.** The interpreter handles the end of input as an unknown word, so it cannot skip one.
- **A program must not store to address 0.** The exit jumps there and needs the PSP's first two bytes to still be `INT 20h`.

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
| `exit`  | Return from a word |
| `key`   | Reads a key with DOS INT 21h function 8 |
| `emit`  | Writes a character with DOS INT 29h |
| `s@`    | State-struct pointer |
| `:`     | Parses the next word, writes a header, and enters compile mode |
| `;`     | Immediate. Compiles `exit` and returns to interpret mode |

The user's bootstrap defines everything else, such as `dup`, `drop`, `over`, `swap`, `if`/`then`, `do`/`loop`, `c@`, `type`, and `."`.

## Architecture

- **The dispatcher tells primitives from colon definitions by the sign bit.** Each compiled cell is a 16-bit address. A primitive's code sits in the image, below 0x8000, so its sign bit is clear. A colon body lives in the heap at `HEAP_BASE = 0xEA8B` or above, so its sign bit is set. `NEXT` is a `lodsw` that falls through into the dispatcher. The dispatcher tests the sign with a one-byte `sahf`, which copies AH's top bit into SF. For a primitive it runs `jmp ax`. For a colon body it pushes IP and enters the body. Because of the sign test, a colon definition needs no `call docol` prologue.
- **Cells are 2 bytes.** The bootstrap hard-codes that size in `: cells lit [ 2 , ] ;` and in `here @ 2 + here !`.
- **Each register has a fixed role.** SI is the Forth instruction pointer, BP is the return-stack pointer, and SP is the data-stack pointer. AX, CX, DX, and DI are scratch. BX holds the address of `state_struct` from startup onward. The code reaches the state variables through the fields of the `state` struc: `state.executing`, `state.input_pointer`, `state.latest`, and `state.here`. They encode as `[bx]`, `[bx+2]`, `[bx+4]`, and `[bx+6]`. Each access takes 2 or 3 bytes, where a `[disp16]` access takes 4.
- **`exit` and `docol` share one body.** Both move the return-stack pointer into SP and keep the data-stack pointer in AX, so native `push` and `pop` reach the return stack. They differ in one instruction. `exit` pops the next IP, and `docol` pushes the old one. `docol` is therefore the whole shared body, and it falls through into `NEXT`. `exit` has three bytes of its own, followed by a single `0x84` byte. That byte is the opcode of `test [di+0x5694], dl`, and the operand bytes of that `test` are `docol`'s first three instructions. The `test` reads one byte and changes only flags, so `exit` passes those three instructions without a jump.
- **The state struct overlays the startup code, which runs once.** `state.executing` starts as the immediate of `mov ch` followed by the opcode of `mov dx`. That value is nonzero, which means execute mode. The first `:` writes `state.executing` as a word, which clears the leftover high byte. `state.input_pointer` starts as `0xC000` because it is the immediate of `mov dx`. The initial values of `state.latest` and `state.here` are data bytes that the CPU executes on its way to the read call. `state.latest` holds `0x1B0`, the address of the chain head, and decodes as `mov al, 1`. AL is unused at that point. `state.here` holds `0xEA8B`, which decodes as `mov bp, dx` and so initialises the return stack.
- **The outer interpreter enters and leaves a word through `NEXT`.** After a match, `xchg ax, si` puts the word's code field address (CFA) in AX, and the interpreter points SI at `main_loop_cell`. The dispatcher runs the word. The word ends with `jmp NEXT`, which loads `main_loop_cell` and jumps back to `main_loop`. The compile path also leaves through `NEXT`, so `:` ends by jumping to the shared code that stores `state.here`. `main_loop_cell` takes no bytes of its own. It is the rel8 byte of `!`'s closing jump followed by `@`'s length byte, and together those two bytes hold `main_loop`'s address.
- **The program reads all input once, at startup.** It uses DOS INT 21h function 3Fh. The buffer starts zeroed, so a zero byte marks the end of input and the parser needs no end-of-input test. A zero byte parses as a one-character word that matches no entry. The scan then reaches the end of the dictionary chain and the program exits. An unknown word exits the same way. The exit has no code of its own. The scan stops at the terminator's zero link with AX = 0, and the dispatcher's `jmp ax` jumps to address 0, where the PSP holds `INT 20h`.
- **Dictionary entry layout.** An entry is a 2-byte link, one byte holding the flags and the name length, the name, and then the code. Bit 7 of that byte marks an immediate word. For a primitive, the CFA is the address of its machine code. For a colon definition, the CFA is the address of its body in the heap. The bootstrap reads the flags byte at `latest @ 2 +`.
- **Fused headers.** The `dw` links set the order of the dictionary chain, so blocks can sit in any physical order. The `fused_header` entries use that freedom. The low byte of a fused header's link is the last code byte of the block before it, and the header emits only the `0x01` high byte. For `exit`, `nand`, `emit`, `s@`, `rp@`, and `0#`, that shared byte is a `jmp` rel8 displacement. For `;`, it is the `ret` opcode of `parse_word`. Each fusion fixes the address of the next entry in the chain at `0x01xx`, where `xx` is the shared byte. The block order is a solution to those address constraints, and the `pin` lines at the end of the source assert each placement at assembly time. The closing jumps of `key`, `rp@`, `sp@`, and `!` target another identical closing jump, not `pushax` or `NEXT` directly. Such a jump still takes two bytes, but its displacement has a different value, and those values are what make the fusions fit. Each of those four words runs one extra jump. The chain terminator is fused as well. `@`'s link field is `!`'s closing jump, the bytes `EB 10`. Read as a link, those bytes point at memory that nothing writes, which reads as length 0 and link 0.
- **`pushax` is a shared tail.** `0#`, `+`, `nand`, and `key` all end by pushing AX. They share one `pushax` block, which pushes AX and jumps to `NEXT`. `+` falls through into `pushax`, and `!` falls through into `@`'s fused jump.

## Notes on the Test Files

`bf.fth` and `hello.fth` are adapted from the [milliForth](https://github.com/fuzzballcat/milliForth) samples. `hello.fth` prints `hello, world`. `bf.fth` runs an embedded Brainfuck program that prints `Hello, World!`.

`runbf` reads the program text at the address `parse` returns, with `over parse_index @ + c@`. The original read `parse_index @ c@`, which uses a 0-based offset as an absolute address. That works only where the input buffer sits at low memory. UtaForth's input buffer is at `0xC000`, so the original prints nothing here.

## Licence

This project is licensed under the [MIT License](LICENSE).
