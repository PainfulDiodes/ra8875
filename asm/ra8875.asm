;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; RA8875 TFT display controller driver
;
; RA8875-specific routines common to all transport implementations.
; Link with exactly one transport module:
;   targets/beanboardspi.asm - hardware SPI (BeanBoardSPI)
;   targets/beanboard.asm    - bit-bang SPI via GPIO (BeanBoard)
;   other targets may of course be added
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

; Public functions - may be called by console.asm or external programs
    PUBLIC ra8875_reset
    PUBLIC ra8875_write_command
    PUBLIC ra8875_write_data
    PUBLIC ra8875_read_data
    PUBLIC ra8875_read_reg
    PUBLIC ra8875_write_reg
    PUBLIC ra8875_reg_0_check
    PUBLIC ra8875_clear_window
    PUBLIC ra8875_display_on
    PUBLIC ra8875_adafruit_tft_enable
    PUBLIC ra8875_initialise
    PUBLIC ra8875_text_mode
    PUBLIC ra8875_cursor_blink
    PUBLIC ra8875_cursor_x
    PUBLIC ra8875_cursor_y
    PUBLIC ra8875_memory_read_write_command
    PUBLIC ra8875_putchar
    PUBLIC ra8875_puts
    PUBLIC ra8875_set_foreground_colour
    PUBLIC ra8875_set_background_colour

; Transport interface (EXTERN - provided by transport module):
;   ra8875_reset_assert  - Assert hardware RESET of the controller
;   ra8875_reset_deassert - Deassert hardware RESET
;   ra8875_cs_start      - Assert CS of the controller 
;   ra8875_cs_end        - Deassert CS
;   ra8875_write         - Write byte
;   ra8875_read          - Read byte
    EXTERN ra8875_reset_assert
    EXTERN ra8875_reset_deassert
    EXTERN ra8875_cs_start
    EXTERN ra8875_cs_end
    EXTERN ra8875_write
    EXTERN ra8875_read

INCLUDE "ra8875.inc"

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; common timing and reset
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

; RA8875 datasheet requires >1ms after writing PLLC1/PLLC2 for PLL lock.
; Each loop iteration: nop(4) + dec bc(6) + ld a,b(4) + or c(4) + jr nz(12) = 30 cycles.
; At 10MHz: 30 cycles = 3us/iteration -> 0x0800 (2048) iterations ~= 6ms.
; If the CPU clock changes, recalculate: iterations = ceil(6000 / (30 / clock_mhz))
; 6ms gives margin for PLL re-lock on warm reset (where re-lock takes longer than on
; cold power-up because the PLL's charge-pump/VCO starts from a non-zero state).
; With 1.5ms (0x0200) the PLL was not yet locked when ra8875_clear_window ran,
; causing MCLR to run at crystal frequency (~12MHz) and take ~500ms instead of ~15ms.
RA8875_SETTLE_DELAY_VAL equ 0x0800

; Register settling delay - used after writing timing registers:
;   PLLC1 (_ra8875_pllc1_init)
;   PLLC2 (_ra8875_pllc2_init)
;   PCSR  (_ra8875_pcsr_init)
_ra8875_reg_settle_delay:
    push bc
    ld bc,RA8875_SETTLE_DELAY_VAL
_ra8875_reg_settle_delay_loop:
    nop
    dec bc
    ld a,b
    or c
    jr nz,_ra8875_reg_settle_delay_loop
    pop bc
    ret

; RESET pin minimum pulse width is nanoseconds, but a short pulse leaves the
; RA8875 internal memory controller in its previous run state. On warm reset this
; causes ra8875_clear_window to hang until timeout (~300-500ms), triggering retries.
; 0x4000 (~50ms at 10MHz) matches the post-deassert settle and ensures a clean reset.
RA8875_RESET_ASSERT_DELAY_VAL equ 0x4000

; Post-deassert: time for chip to complete internal POR before SPI is attempted.
; Adafruit library uses 100ms (0x8000) as a conservative default.
; 0x4000 (16384) gives ~50ms at 10MHz - sufficient for chip stabilisation.
; If the CPU clock changes, recalculate: iterations = ceil(50000 / (30 / clock_mhz))
; If intermittent init failures occur, increase to 0x6000 (~75ms) or 0x8000 (~100ms).
RA8875_RESET_DELAY_VAL equ 0x4000

; Timeout for ra8875_clear_window poll loop.
; 0x8000 (32768) iterations ~= 100ms at 10MHz (same loop body as reset delay).
; If the CPU clock changes, recalculate: iterations = ceil(100000 / (30 / clock_mhz))
RA8875_MCLR_TIMEOUT equ 0x8000

; Short delay for RESET-asserted phase (~1.5ms at 10MHz)
_ra8875_reset_assert_delay:
    push bc
    ld bc,RA8875_RESET_ASSERT_DELAY_VAL
_ra8875_reset_assert_delay_loop:
    nop
    dec bc
    ld a,b
    or c
    jr nz,_ra8875_reset_assert_delay_loop
    pop bc
    ret

; Post-deassert settling delay (~50ms at 10MHz)
_ra8875_reset_delay:
    push bc
    ld bc,RA8875_RESET_DELAY_VAL
_ra8875_reset_delay_loop:
    nop
    dec bc
    ld a,b
    or c
    jr nz,_ra8875_reset_delay_loop
    pop bc
    ret

; Hardware reset - assert RESET briefly, deassert, then wait for chip to stabilise.
; The RA8875 RESET minimum pulse width is in the nanosecond range; ~1.5ms is ample.
; Post-deassert delay allows the chip to complete its internal POR sequence.
ra8875_reset:
    call ra8875_reset_assert
    call _ra8875_reset_assert_delay     ; ~1.5ms RESET asserted
    call ra8875_reset_deassert
    call _ra8875_reset_delay            ; ~50ms settle after deassert
    ret


;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; basic RA8875 routines
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

; Write a command to RA8875
; A = command parameter
ra8875_write_command:
    push af
    push bc
    ld c,a ; stash the data
    call ra8875_cs_start
    ld a,RA8875_CMDWRITE
    call ra8875_write
    ld a,c ; recover the data to send
    call ra8875_write
    call ra8875_cs_end
    pop bc
    pop af
    ret

; Write data to RA8875
; A = data
ra8875_write_data:
    push af
    push bc
    ld c,a ; stash the data
    call ra8875_cs_start
    ld a,RA8875_DATAWRITE
    call ra8875_write
    ld a,c ; recover the data to send
    call ra8875_write
    call ra8875_cs_end
    pop bc
    pop af
    ret

; read data from RA8875
; returns data in A
ra8875_read_data:
    push bc
    call ra8875_cs_start
    ld a,RA8875_DATAREAD
    call ra8875_write
    call ra8875_read
    ld b,a ; stash data
    call ra8875_cs_end
    ld a,b ; restore data
    pop bc
    ret


;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; ra8875 register access routines
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

; read from RA8875 register
; A = register number to read
ra8875_read_reg:
    call ra8875_write_command
    call ra8875_read_data
    ret

; A = register number
; B = data
ra8875_write_reg:
    push af
    call ra8875_write_command ; A = register number
    ld a,b
    call ra8875_write_data
    pop af
    ret

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; higher level RA8875 routines
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

; Check RA8875 register 0 for expected value
; Z flag set if matched, reset if not
; destroys A
ra8875_reg_0_check:
    ld a,0x00 ; register number
    call ra8875_read_reg
    cp RA8875_REG_0_VAL ; sets Z flag if matched
    ret

_ra8875_pllc1_init:
    push af
    push bc
    ld a,RA8875_PLLC1
    ld b,RA8875_PLLC1_VAL
    call ra8875_write_reg
    call _ra8875_reg_settle_delay
    pop bc
    pop af
    ret

_ra8875_pllc2_init:
    push af
    push bc
    ld a,RA8875_PLLC2
    ld b,RA8875_PLLC2_VAL
    call ra8875_write_reg
    call _ra8875_reg_settle_delay
    pop bc
    pop af
    ret

_ra8875_sysr_init:
    push af
    push bc
    ld a,RA8875_SYSR
    ld b,RA8875_SYSR_16BPP | RA8875_SYSR_MCU8
    call ra8875_write_reg
    pop bc
    pop af
    ret

_ra8875_pcsr_init:
    push af
    push bc
    ld a,RA8875_PCSR
    ld b,RA8875_PCSR_VAL
    call ra8875_write_reg
    call _ra8875_reg_settle_delay
    pop bc
    pop af
    ret

_ra8875_horizontal_settings_init:
    push af
    push bc
    ld a,RA8875_HDWR
    ld b,RA8875_HDWR_VAL
    call ra8875_write_reg
    ld a,RA8875_HNDFTR
    ld b,RA8875_HNDFTR_VAL
    call ra8875_write_reg
    ld a,RA8875_HNDR
    ld b,RA8875_HNDR_VAL
    call ra8875_write_reg
    ld a,RA8875_HSTR
    ld b,RA8875_HSTR_VAL
    call ra8875_write_reg
    ld a,RA8875_HPWR
    ld b,RA8875_HPWR_VAL
    call ra8875_write_reg
    pop bc
    pop af
    ret

_ra8875_vertical_settings_init:
    push af
    push bc
    ld a,RA8875_VDHR0
    ld b,RA8875_VDHR0_VAL
    call ra8875_write_reg
    ld a,RA8875_VDHR1
    ld b,RA8875_VDHR1_VAL
    call ra8875_write_reg
    ld a,RA8875_VNDR0
    ld b,RA8875_VNDR0_VAL
    call ra8875_write_reg
    ld a,RA8875_VNDR1
    ld b,RA8875_VNDR1_VAL
    call ra8875_write_reg
    ld a,RA8875_VSTR0
    ld b,RA8875_VSTR0_VAL
    call ra8875_write_reg
    ld a,RA8875_VSTR1
    ld b,RA8875_VSTR1_VAL
    call ra8875_write_reg
    ld a,RA8875_VPWR
    ld b,RA8875_VPWR_VAL
    call ra8875_write_reg
    pop bc
    pop af
    ret

_ra8875_horizontal_active_window_init:
    push af
    push bc
    ld a,RA8875_HSAW0
    ld b,RA8875_HSAW0_VAL
    call ra8875_write_reg
    ld a,RA8875_HSAW1
    ld b,RA8875_HSAW1_VAL
    call ra8875_write_reg
    ld a,RA8875_HEAW0
    ld b,RA8875_HEAW0_VAL
    call ra8875_write_reg
    ld a,RA8875_HEAW1
    ld b,RA8875_HEAW1_VAL
    call ra8875_write_reg
    pop bc
    pop af
    ret

_ra8875_vertical_active_window_init:
    push af
    push bc
    ld a,RA8875_VSAW0
    ld b,RA8875_VSAW0_VAL
    call ra8875_write_reg
    ld a,RA8875_VSAW1
    ld b,RA8875_VSAW1_VAL
    call ra8875_write_reg
    ld a,RA8875_VEAW0
    ld b,RA8875_VEAW0_VAL
    call ra8875_write_reg
    ld a,RA8875_VEAW1
    ld b,RA8875_VEAW1_VAL
    call ra8875_write_reg
    pop bc
    pop af
    ret

ra8875_clear_window:
    push af
    push bc
    push de
    ld a,RA8875_MCLR
    ld b,RA8875_MCLR_START | RA8875_MCLR_FULL
    call ra8875_write_reg
    ld de,RA8875_MCLR_TIMEOUT
    ; wait for clear to complete
_ra8875_clear_wait:
    ld a,RA8875_MCLR            ; reload register address: ra8875_read_reg destroys A
    call ra8875_read_reg
    and RA8875_MCLR_READSTATUS  ; test bit 7 only (matches Adafruit library behaviour)
    jr z,_ra8875_clear_done     ; bit 7 clear = done
    dec de
    ld a,d
    or e
    jr nz,_ra8875_clear_wait
    ; timeout: return with error (NZ)
    pop de
    pop bc
    pop af
    or 1
    ret
_ra8875_clear_done:
    pop de
    pop bc
    pop af
    cp a                        ; clear flags (Z = success)
    ret

; Configure the full-screen scroll window and enable scrolling for both layers.
; Called once during initialisation.
_ra8875_scroll_window_init:
    push af
    push bc
    ld a,RA8875_HOFS0
    ld b,0x00
    call ra8875_write_reg       ; horizontal start low = 0
    ld a,RA8875_HOFS1
    ld b,0x00
    call ra8875_write_reg       ; horizontal start high = 0
    ld a,RA8875_SCVSTR0
    ld b,0x00
    call ra8875_write_reg       ; vertical start low = 0
    ld a,RA8875_SCVSTR1
    ld b,0x00
    call ra8875_write_reg       ; vertical start high = 0
    ld a,RA8875_HEND0
    ld b,0x1F
    call ra8875_write_reg       ; horizontal end low (799 = 0x031F)
    ld a,RA8875_HEND1
    ld b,0x03
    call ra8875_write_reg       ; horizontal end high
    ld a,RA8875_VEND0
    ld b,0xDF
    call ra8875_write_reg       ; vertical end low (479 = 0x01DF)
    ld a,RA8875_VEND1
    ld b,0x01
    call ra8875_write_reg       ; vertical end high
    ld a,RA8875_SCROLL_MODE
    ld b,0x00
    call ra8875_write_reg       ; scroll mode: scroll both layers
    ld a,RA8875_VOFS0
    ld b,0x00
    call ra8875_write_reg       ; vertical scroll offset low = 0
    ld a,RA8875_VOFS1
    ld b,0x00
    call ra8875_write_reg       ; vertical scroll offset high = 0
    pop bc
    pop af
    ret

ra8875_display_on:
    push af
    push bc
    ld a,RA8875_PWRR
    ld b,RA8875_PWRR_NORMAL | RA8875_PWRR_DISPON
    call ra8875_write_reg
    pop bc
    pop af
    ret

; GPIOX wired to enable TFT display
ra8875_adafruit_tft_enable:
    push af
    push bc
    ld a,RA8875_GPIOX
    ld b,0x01
    call ra8875_write_reg
    pop bc
    pop af
    ret

; PWM1 wired for backlight control
_ra8875_backlight_init:
    push af
    push bc
    ld a,RA8875_P1CR
    ld b,RA8875_P1CR_VAL
    call ra8875_write_reg
    ld a,RA8875_P1DCR
    ld b,0xff
    call ra8875_write_reg
    pop bc
    pop af
    ret

;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; top level RA8875 routines
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

ra8875_initialise:
    call ra8875_reset
    call ra8875_reg_0_check
    ret nz ; error

    call _ra8875_pllc1_init
    call ra8875_reg_0_check
    ret nz ; error

    call _ra8875_pllc2_init
    call ra8875_reg_0_check
    ret nz ; error

    call _ra8875_sysr_init

    call _ra8875_pcsr_init
    call ra8875_reg_0_check
    ret nz ; error

    call _ra8875_horizontal_settings_init
    call _ra8875_vertical_settings_init
    call _ra8875_horizontal_active_window_init
    call _ra8875_vertical_active_window_init
    call ra8875_clear_window
    ret nz ; error (timeout)
    call _ra8875_scroll_window_init

    call ra8875_display_on
    call ra8875_adafruit_tft_enable
    call _ra8875_backlight_init
    call ra8875_text_mode

    cmp a ; clear error flag
    ret

; TODO this could be simpler if we just need to initialise for text mode
ra8875_text_mode:
    push af
    ; Set text mode
    ld a,RA8875_MWCR0
    call ra8875_write_command
    call ra8875_read_data
    or RA8875_MWCR0_TXTMODE ; set text mode bit
    call ra8875_write_data
    ; Select the internal (ROM) font
    ld a,RA8875_FNCR0
    call ra8875_write_command
    call ra8875_read_data
    and 0b01011111 ; Clear bits 7 and 5
    call ra8875_write_data
    pop af
    ret

; TODO compress/rationalise this function and check it still works!
; A = blink rate (0-255)
ra8875_cursor_blink:
    push af
    push bc
    ld b,a ; stash blink rate in B
    ld a,RA8875_MWCR0
    call ra8875_write_command
    call ra8875_read_data
    or RA8875_MWCR0_CURSOR ; set cursor visible bit
    call ra8875_write_data

    ld a,RA8875_MWCR0
    call ra8875_write_command
    call ra8875_read_data
    or RA8875_MWCR0_BLINK ; set blink bit
    call ra8875_write_data

    ld a,RA8875_BTCR
    call ra8875_write_command
    ld a,b ; restore blink rate
    call ra8875_write_data
    pop bc
    pop af
    ret

; HL = x position
ra8875_cursor_x:
    push af
    push hl
    ld a,RA8875_F_CURXL
    call ra8875_write_command
    ld a,l
    call ra8875_write_data
    ld a,RA8875_F_CURXH
    call ra8875_write_command
    ld a,h
    call ra8875_write_data
    pop hl
    pop af
    ret

; HL = y position
ra8875_cursor_y:
    push af
    push hl
    ld a,RA8875_F_CURYL
    call ra8875_write_command
    ld a,l
    call ra8875_write_data
    ld a,RA8875_F_CURYH
    call ra8875_write_command
    ld a,h
    call ra8875_write_data
    pop hl
    pop af
    ret

ra8875_memory_read_write_command:
    push af
    ld a,RA8875_MRWC
    call ra8875_write_command
    pop af
    ret

; A = character to write
ra8875_putchar:
    push af
    push bc
    ld b,a ; stash char in B
    ld a,RA8875_MRWC
    call ra8875_write_command
    ld a,b ; restore char to A
    call ra8875_write_data
    pop bc
    pop af
    ret

; HL = pointer to null-terminated string
; TODO could be improved by calling ra8875_write_data directly
ra8875_puts:
    push af
    push bc
_ra8875_puts_loop:
    ld a,(hl)
    cp 0
    jr z,_ra8875_puts_done
    call ra8875_putchar
    inc hl
    jr _ra8875_puts_loop
_ra8875_puts_done:
    pop bc
    pop af
    ret


;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; colour setting
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

; Lookup table: 3 bytes per entry (R, G, B), indexed by RA8875_COL_* constants.
_ra8875_colour_table:
    defb RA8875_COL_BLACK_R,   RA8875_COL_BLACK_G,   RA8875_COL_BLACK_B
    defb RA8875_COL_RED_R,     RA8875_COL_RED_G,     RA8875_COL_RED_B
    defb RA8875_COL_GREEN_R,   RA8875_COL_GREEN_G,   RA8875_COL_GREEN_B
    defb RA8875_COL_BLUE_R,    RA8875_COL_BLUE_G,    RA8875_COL_BLUE_B
    defb RA8875_COL_YELLOW_R,  RA8875_COL_YELLOW_G,  RA8875_COL_YELLOW_B
    defb RA8875_COL_CYAN_R,    RA8875_COL_CYAN_G,    RA8875_COL_CYAN_B
    defb RA8875_COL_MAGENTA_R, RA8875_COL_MAGENTA_G, RA8875_COL_MAGENTA_B
    defb RA8875_COL_WHITE_R,   RA8875_COL_WHITE_G,   RA8875_COL_WHITE_B

; Private: write R/G/B from colour table to three consecutive registers starting at C.
; C = base register (RA8875_FGCR0 or RA8875_BGCR0); A = colour constant (RA8875_COL_*)
; Preserves DE, HL. Does not preserve AF or BC (both are input parameters).
_ra8875_set_colour:
    push de
    push hl
    ld hl,_ra8875_colour_table
    ld d,a          ; stash colour index in D
    add a,a         ; A = index * 2
    add a,d         ; A = index * 3
    ld e,a
    ld d,0
    add hl,de       ; HL = &table[index * 3]
    ld a,c
    ld b,(hl)
    call ra8875_write_reg   ; write R
    inc hl
    inc c
    ld a,c
    ld b,(hl)
    call ra8875_write_reg   ; write G
    inc hl
    inc c
    ld a,c
    ld b,(hl)
    call ra8875_write_reg   ; write B
    pop hl
    pop de
    ret

; Set text foreground colour.
; A = colour constant (RA8875_COL_*). Preserves all registers.
ra8875_set_foreground_colour:
    push af
    push bc
    ld c,RA8875_FGCR0
    call _ra8875_set_colour
    pop bc
    pop af
    ret

; Set text background colour.
; A = colour constant (RA8875_COL_*). Preserves all registers.
ra8875_set_background_colour:
    push af
    push bc
    ld c,RA8875_BGCR0
    call _ra8875_set_colour
    pop bc
    pop af
    ret
