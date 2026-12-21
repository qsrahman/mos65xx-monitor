# mos65xx-monitor

A macOS app for running 6502 programs on the [mos65xx](../mos65xx) core. It needs macOS 26 or newer, Xcode, [cc65](https://cc65.github.io) for the editor, and the `mos65xx` checkout next to this one: `Sources/CM6502` links to its sources.

```sh
swift run Monitor Samples/hello.bin   # run from the terminal
./make-app.sh                         # or build "build/M6502 Monitor.app"
swift test                            # machine tests, no UI
```

The toolbar and the **Machine** menu load a raw binary (⌘L), reset (⇧⌘R), step one clock cycle (⌘J) or one instruction (⌘K), step over a subroutine call (⇧⌘K), and run or pause (⌘R). Loading clears memory, points the reset vector at the load address and resets.

## Writing programs

**File > New** (⌘N) or **Open…** (⌘O) gives a source window, with the usual macOS saving, renaming and reverting. **Assemble & Load** (⌘B) runs `ca65` and `ld65` on the text, saved or not, and loads the result. Code needs no `.org`: it is linked to run at the load address. Errors are listed below the editor and their lines are marked; click one to select its line. `.include` and `.incbin` look beside the saved file. `swift run Monitor program.s` opens that file.

This needs cc65 (`brew install cc65`), found on `PATH` or in `/opt/homebrew/bin`, `/usr/local/bin` or `/opt/local/bin`. Build the app with `./make-app.sh` to have the Finder offer it for `.s` files.

## Debugging

- **Disassembly** starts at the current instruction. Click a line's circle, double-click the line, or use **Break at** to set a breakpoint by label or hexadecimal address. On reassembly, a breakpoint on a label moves with it, and goes if the label does; others stay at their address. A run stops after the opcode fetch at a breakpoint. **Step Over** runs a `JSR` to its return, however deep the subroutine goes, and is an ordinary step for any other instruction; right-click a line and choose **Run to Here** to run to it without a breakpoint.
- **Show at** lists code from a label or hexadecimal address, until the machine next moves or you choose **Follow PC**.
- **Labels** from an assembled program appear in the disassembly and in place of operand addresses. Constants show too if they are above `$FF`. A raw binary has none.
- **Memory** shows one 256-byte page. Step through pages, jump to the program counter's page (**PC**) or the stack (**SP**), or type a label or address in **Go to**. The terminal and memory panels share a divider you can drag.
- **Cycle trace** lists the last 200 bus cycles, newest first, with the registers after each. It fills in when a run stops. Select rows (⌘A for all) and copy them (⌘C) to paste them oldest first in the core's own one-line format. The bar along the bottom shows whether the machine is running and any error.
- **IRQ**, **NMI** and **RDY** drive the input lines. IRQ is a level and NMI acts when it is switched on. With RDY off, a step runs a single held cycle. Loading releases all three.

`Samples/interrupts.bin` installs handlers that print `I` and `N`. `Samples/subroutine.s` prints through a `JSR`, to try Step Over on.

## The machine

64 KB of RAM and two special addresses:

| Address | Effect |
|---|---|
| `$F001` | A write appends the byte to the output |
| `$F004` | A read takes the next input byte, or 0 if there is none |

All opcodes run. A JAM opcode stops the machine with a message.

The samples are built from their `.s` files, for example:

```sh
ca65 Samples/hello.s -o hello.o
ld65 -t none -o Samples/hello.bin hello.o
```
