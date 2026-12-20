; Prints a greeting, then echoes what is typed. Load at $8000.
        .org $8000

OUT     = $F001
IN      = $F004

start:  cld
        ldx #0
next:   lda message,x
        beq echo
        sta OUT
        inx
        bne next
echo:   lda IN
        beq echo
        sta OUT
        jmp echo

message:
        .byte "Hello from the 6502", 10, 0
