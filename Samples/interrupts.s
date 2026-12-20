; Counts in $10 while waiting. IRQ prints I, NMI prints N. Load at $8000.
        .org $8000

OUT     = $F001

start:  cld
        ldx #$FF
        txs
        lda #<irq           ; the vectors are RAM, so install the handlers
        sta $FFFE
        lda #>irq
        sta $FFFF
        lda #<nmi
        sta $FFFA
        lda #>nmi
        sta $FFFB
        cli
loop:   inc $10
        jmp loop

irq:    pha
        lda #'I'
        sta OUT
        pla
        rti

nmi:    pha
        lda #'N'
        sta OUT
        pla
        rti
