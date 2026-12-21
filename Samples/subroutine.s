; Prints a line through a subroutine. Step Over on the JSR runs the whole call. Load at $8000.
        .org $8000

OUT     = $F001

start:  ldx #0
next:   lda message,x
        beq done
        jsr put
        inx
        bne next
done:   jmp done

put:    sta OUT
        rts

message:
        .byte "Stepped over", 10, 0
