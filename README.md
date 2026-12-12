# 🌸 UtaForth

> UtaForth is a 237-byte Forth for 16-bit DOS, written entirely in NASM.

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
- `sp@` needs `push sp` to save the original SP, as it does on a 286 or later. `0#` requires the undocumented [`salc` instruction](https://pushbx.org/ecm/doc/insref.pdf#page=113).
- BX and DF must both be 0 at .COM entry.
- Memory after the input must read as zero so the parser can detect the end of input. The dictionary scan also needs a zero word at `0x0DEB`.

## Caveats

- **The cut-off for oversized input depends on the host.** The startup code loads only CH, with `mov ch, 0x20`, and keeps whatever CL held at entry. The read therefore accepts between 0x2000 and 0x20FF bytes. Input that fits the 8 KB buffer behaves the same on every host.
- **An unknown word ends the program.** The interpreter handles the end of input as an unknown word, so it cannot skip one.
- **Keep user definitions at or above `0xC000`.** Below that address, the scan can mistake a dictionary link for the end of the chain. If you move the heap from `0xEA8B`, keep it clear of the input buffer and both stacks.
- **A stray `;` still compiles `exit`.** It sets the low byte of `state.executing` to 1 even in interpret mode.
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
- **BX saves one or two bytes per state access.** On each pass, `main_loop` loads the address of `state_struct` into BX. Instructions that access its fields take 2 or 3 bytes each. The same instructions with absolute addresses take 4 bytes. SI holds the Forth instruction pointer, BP the return-stack pointer, and SP the data-stack pointer. AX, CX, DX, and DI are scratch registers.
- **`exit` and `docol` share their last four instructions.** Both save the data-stack pointer in AX and switch SP to the return stack. `docol` pushes the caller's instruction pointer. `exit` pops it. The shared code restores SP, updates BP, and loads the next instruction pointer into SI. It jumps to `NEXT` through the `sp@` header.

  `exit` skips the first three instructions of `docol` without a jump. After `pop bp`, the CPU reads `0x84` and those three bytes as `test [di+0x5694], dl`. The `test` reads one byte and changes only the flags.
- **The state struct reuses eight bytes of startup code.** The nonzero value of `state.executing` selects interpret mode. The first `:` clears both bytes.

  | Field | Operand | Initial value | Use at startup |
  | --- | --- | --- | --- |
  | `state.executing` | `[bx]` | `0xBA20` | `mov ch, 0x20` supplies the low byte. The opcode of `mov dx, 0xC000` supplies the high byte. |
  | `state.input_pointer` | `[bx+2]` | `0xC000` | `mov dx, 0xC000` loads the input buffer address into DX. |
  | `state.latest` | `[bx+4]` | `0x0134` | The address of the `;` header decodes as `xor al, 1`. DOS takes the function number from AH and overwrites AX. |
  | `state.here` | `[bx+6]` | `0xEA8B` | The heap address decodes as `mov bp, dx`, which initialises the return-stack pointer. |

- **`main_loop_cell` holds the address of `main_loop`.** After a match, `xchg ax, si` puts the word's code field address (CFA) in AX. The interpreter points SI at `main_loop_cell` so `NEXT` can return to `main_loop` after running or compiling the word. The compiler and `:` share `store_here`, which updates `state.here`.
- **The program reads all input once, at startup.** It uses DOS INT 21h function 3Fh. The buffer starts zeroed, so a zero byte marks the end of input and the parser needs no end-of-input test. A zero byte parses as a one-character word that matches no entry. The scan then reaches the end of the dictionary chain and the program exits. An unknown word exits the same way. The exit has no code of its own. The scan stops at the terminator's zero link with AX = 0, and the dispatcher's `jmp ax` jumps to address 0, where the PSP holds `INT 20h`.
- **Dictionary entry layout.** An entry is a 2-byte link, one byte holding the flags and the name length, the name, and then the code. Bit 7 of that byte marks an immediate word. For a primitive, the CFA is the address of its machine code. For a colon definition, the CFA is the address of its body in the heap. The bootstrap reads the flags byte at `latest @ 2 +`.
- **The dictionary scan tests two bits per link.** `lodsw` loads the link into AX. `sahf` copies bit 0 of AH into CF and bit 6 into ZF. Links to `0x01xx` or `0x0DEB` set CF. Heap links set ZF. Only the zero link clears both flags, so `ja` takes the exit path.
- **The parser swaps SI with `state.input_pointer` twice using one `xchg`.** Carry is set on entry, so `jc parse_start` branches to the scanner. There, `add al, -33` sets carry for bytes above `0x20` and clears it for a delimiter. After the second swap, `jc` falls through to `ret`.
  - When `:` calls `parse_with_carry_set`, the dispatcher's `sahf` has already set carry.
  - `main_loop` calls `parse_outer_via_stc` at the `F9` displacement of `jc .scan_via_clc`. The CPU reads `F9` as `stc`. The following `dec si` preserves carry, and the dictionary scan overwrites SI.

  To get the `F9` displacement, `jc` targets the byte before `inc cx`, the `F8` displacement of `jb .skip`. Each time the scan repeats, the CPU reads `F8` as `clc`.
- **Seven headers save a byte each.** `fused_header` emits only the high byte of the link, `0x01`. The preceding instruction supplies the low byte. For `:`, `rp@`, `+`, `nand`, `emit`, and `@`, that byte is a short jump displacement. `exit` uses the last byte of `jmp ax`. The `pin` checks verify the addresses at assembly time.
- **`s@` saves a two-byte jump by falling through to the `sp@` header.** `exit` and `docol` jump to the same header. The link to `emit` and the name length form `A9 01 03`. The CPU reads these bytes as `test ax, 0x0301`, which clears carry. The next two bytes, `73 70`, spell `sp` and encode `jnc +0x70` to the closing jump of `@`.
- **Three bytes hold a jump and two addresses.** In `EB 0D 01`, `EB 0D` encodes both the `jmp NEXT` at the end of `store_here` and the link from `!` to `0x0DEB`. In `main_loop_cell`, the displacement `0D` and the name length `01` form `0x010D`, the address of `main_loop`.
- **`:` saves SI in AX while copying the name.** `xchg ax, dx` and `xchg ax, si` move the name address from DX to SI. After `rep movsb`, another `xchg ax, si` restores the caller's instruction pointer.
- **The compiler executes the `;` header as code.**
  - For an ordinary word, the CPU reads the link to `rp@` as `jz +1`. The preceding `jnz` fell through, so `jz` skips the flags byte. The next four bytes encode `cmp cx, [bx+si+0xD727]`, which leaves the word's address in AX.
  - For `;`, the CPU starts four bytes later at `cfa_semi` with `AX = 0x0138`. It stores AH in `state.executing` to select interpret mode. Then `xlatb` loads AL from `BX + AL = 0x013B`. The byte there is `0x87`, the opcode of the next `xchg`. AX now holds `0x0187`, the address of `cfa_exit`.

  Both paths reach `compile_and_next`, where `xchg` swaps DI with `state.here`. `stosw` writes AX to the heap and advances DI by two bytes. `store_here` writes DI back to `state.here`.
- **Five words share `pushax`.** `@` loads AX and falls through. `+` and `nand` jump to the final `jmp pushax` in `key`. For `0#`, `neg ax` sets carry for nonzero inputs. `salc` copies carry into every bit of AL. `0#` then jumps to the `cbw` in `key` to sign-extend AL to `0xFFFF` or zero.

## Notes on the Test Files

`bf.fth` and `hello.fth` are adapted from the [milliForth](https://github.com/fuzzballcat/milliForth) samples. `hello.fth` prints `hello, world`. `bf.fth` runs an embedded Brainfuck program that prints `Hello, World!`.

`runbf` reads the program text at the address `parse` returns, with `over parse_index @ + c@`. The original read `parse_index @ c@`, which uses a 0-based offset as an absolute address. That works only where the input buffer sits at low memory. UtaForth's input buffer is at `0xC000`, so the original prints nothing here.

## Licence

This project is licensed under the [MIT License](LICENSE).
