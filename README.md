# mos65xx-monitor

A macOS app for running 6502 programs on the [mos65xx](../mos65xx) core. It needs macOS 14 or newer, Xcode, and the `mos65xx` checkout next to this one: `Sources/CM6502` links to its sources.

```sh
swift run Monitor Samples/hello.bin   # run from the terminal
./make-app.sh                         # or build "build/M6502 Monitor.app"
swift test                            # machine tests, no UI
```

**Load…** clears memory, loads a raw binary at the address shown, points the reset vector there and resets. **Step Cycle** (⌘J) runs one clock cycle, **Step** (⌘K) finishes the current instruction, and **Run**/**Pause** (⌘R) runs freely.

## The machine

64 KB of RAM and two special addresses:

| Address | Effect |
|---|---|
| `$F001` | A write appends the byte to the output |
| `$F004` | A read takes the next input byte, or 0 if there is none |

Only documented opcodes run; an undocumented one stops the machine with a message.

`Samples/hello.bin` is built from `Samples/hello.s`:

```sh
ca65 Samples/hello.s -o hello.o
ld65 -t none -o Samples/hello.bin hello.o
```
