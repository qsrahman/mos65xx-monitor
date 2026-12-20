# mos65xx-monitor

A macOS app for running 6502 programs on the [mos65xx](../mos65xx) core. It needs macOS 14 or newer, Xcode, [cc65](https://cc65.github.io) for the editor, and the `mos65xx` checkout next to this one: `Sources/CM6502` links to its sources.

```sh
swift run Monitor Samples/hello.bin   # run from the terminal
./make-app.sh                         # or build "build/M6502 Monitor.app"
swift test                            # machine tests, no UI
```

**Load…** clears memory, loads a raw binary at the address shown, points the reset vector there and resets. **Step Cycle** (⌘J) runs one clock cycle, **Step** (⌘K) finishes the current instruction, and **Run**/**Pause** (⌘R) runs freely.

## Writing programs

**Source…** (⌘E) opens the editor. **Assemble & Load** (⌘B) runs `ca65` and `ld65` on the text, saved or not, and loads the result at the address shown. Code needs no `.org`: it is linked to run there. Errors are listed below the editor and their lines are marked; click one to select its line. `.include` and `.incbin` look beside the saved file. Running `swift run Monitor program.s` opens that file in the editor.

This needs cc65 (`brew install cc65`), found on `PATH` or in `/opt/homebrew/bin`, `/usr/local/bin` or `/opt/local/bin`.

## Debugging

- **Disassembly** starts at the current instruction. Click a line, or use **Break at**, to set or clear a breakpoint. A run stops after the opcode fetch at a breakpoint.
- **Cycle trace** lists the last 200 bus cycles with the registers after each.
- **IRQ asserted**, **NMI asserted** and **RDY (ready)** drive the input lines. IRQ is a level and NMI acts when it is switched on. With RDY off, **Step** runs a single held cycle. **Load…** releases all three.

`Samples/interrupts.bin` installs handlers that print `I` and `N`.

## The machine

64 KB of RAM and two special addresses:

| Address | Effect |
|---|---|
| `$F001` | A write appends the byte to the output |
| `$F004` | A read takes the next input byte, or 0 if there is none |

Only documented opcodes run; an undocumented one stops the machine with a message.

The samples are built from their `.s` files, for example:

```sh
ca65 Samples/hello.s -o hello.o
ld65 -t none -o Samples/hello.bin hello.o
```
