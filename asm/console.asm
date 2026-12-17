;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; RA8875 console layer
;
; Implements a scrolling text console on top of the RA8875 text rendering
; hardware. Uses the RA8875's own cursor and handles scrolling via the RA8875
; vertical offset register, tracking cursor position and scroll state in RAM.
;
; The RA8875 applies the scroll offset when it displays characters, but not
; when it displays the cursor. So if the screen has been scrolled, writing text
; and displaying the cursor need different row positions: the row in display
; memory for writing text, and the row on the screen for displaying the cursor.
; The position has to be changed between the two. The cursor is therefore
; hidden while text is actually being written, as otherwise the cursor would
; flicker on a different line.
;
; ra8875_console_putchar handles this automatically: if the cursor is showing,
; it hides it, writes the character, and shows it again. This slows things
; down, but a client can improve performance by using
; ra8875_console_cursor_hide and ra8875_console_cursor_show to manage cursor
; visibility. The Marvin console, for example, uses these to show the cursor
; only while actually waiting for user input.
;
; Public interface:
;   ra8875_console_init              - initialise state; call after ra8875_initialise
;   ra8875_console_set_text_size     - set the text size (RA8875_TEXT_SIZE_*) in A, and clear the screen
;   ra8875_console_get_columns       - get the number of columns in A
;   ra8875_console_putchar           - write character in A to console
;   ra8875_console_cursor_x          - set cursor column to A (0..columns-1)
;   ra8875_console_cursor_y          - set cursor row to A (0..rows-1, logical)
;   ra8875_console_cursor_show       - show the cursor
;   ra8875_console_cursor_hide       - hide the cursor: writing is faster
;   ra8875_console_set_cursor_shape  - set the cursor's shape (RA8875_CURSOR_BLOCK or _UNDERLINE)
;   ra8875_console_set_background_colour - set the background colour to A (RA8875_COL_*)
;
;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

    INCLUDE "ra8875.inc"

    PUBLIC ra8875_console_putchar
    PUBLIC ra8875_console_init
    PUBLIC ra8875_console_get_columns
    PUBLIC ra8875_console_set_text_size
    PUBLIC ra8875_console_cursor_x
    PUBLIC ra8875_console_cursor_y
    PUBLIC ra8875_console_cursor_show
    PUBLIC ra8875_console_cursor_hide
    PUBLIC ra8875_console_set_cursor_shape

    EXTERN ra8875_putchar
    EXTERN ra8875_cursor_x
    EXTERN ra8875_cursor_y
    EXTERN ra8875_write_reg
    EXTERN ra8875_read_reg
    EXTERN ra8875_clear_window
    EXTERN ra8875_set_foreground_colour

    EXTERN RA8875_RAMSTART

    PUBLIC ra8875_console_set_background_colour
    EXTERN ra8875_set_background_colour

    ; recognised control characters
    CHAR_BS  equ 0x08               ; backspace
    CHAR_LF  equ 0x0a               ; line feed / newline
    CHAR_CR  equ 0x0d               ; carriage return
    CHAR_DEL equ 0x7f               ; DEL (backspace key on most terminals)

    ; RAM variables: layout and sizes in ra8875.inc
    RA8875_CURSOR_COL     equ RA8875_RAMSTART + RA8875_CURSOR_COL_OFS
    RA8875_CURSOR_ROW     equ RA8875_RAMSTART + RA8875_CURSOR_ROW_OFS
    RA8875_SCROLL_TOP     equ RA8875_RAMSTART + RA8875_SCROLL_TOP_OFS
    RA8875_CURSOR_VISIBLE equ RA8875_RAMSTART + RA8875_CURSOR_VISIBLE_OFS
    RA8875_BG_COLOUR      equ RA8875_RAMSTART + RA8875_BG_COLOUR_OFS
    RA8875_TEXT_SIZE      equ RA8875_RAMSTART + RA8875_TEXT_SIZE_OFS
    RA8875_FG_COLOUR      equ RA8875_RAMSTART + RA8875_FG_COLOUR_OFS

    ; MWCR0 values: text mode, with the blinking cursor off or on
    _MWCR0_CURSOR_OFF equ RA8875_MWCR0_TXTMODE | RA8875_MWCR0_BLINK
    _MWCR0_CURSOR_ON  equ _MWCR0_CURSOR_OFF | RA8875_MWCR0_CURSOR


; Initialise RA8875 console state.
; Sets a block cursor, normal size and green on black, then clears the screen with the
; cursor showing at the top left. Call ra8875_initialise first.
ra8875_console_init:
    ; blinking block cursor, hidden until the end
    xor a
    ld (RA8875_CURSOR_VISIBLE),a
    ld a,RA8875_MWCR0
    ld b,_MWCR0_CURSOR_OFF
    call ra8875_write_reg
    ld a,RA8875_BTCR
    ld b,RA8875_CURSOR_BLINK_RATE
    call ra8875_write_reg
    ld a,RA8875_CURHS
    ld b,RA8875_CHAR_W - 1
    call ra8875_write_reg
    ld a,RA8875_CURSOR_BLOCK
    call ra8875_console_set_cursor_shape
    ; black background: the screen is cleared to it
    ld a,RA8875_COL_BLACK
    call ra8875_console_set_background_colour
    ; normal size
    ld a,RA8875_TEXT_SIZE_NORMAL
    ld (RA8875_TEXT_SIZE),a
    ld a,RA8875_FNCR1
    ld b,RA8875_FNCR1_X1
    call ra8875_write_reg
    ; set text colour to green; the cursor is drawn in it too
    ld a,RA8875_COL_GREEN
    ld (RA8875_FG_COLOUR),a
    call ra8875_set_foreground_colour
    call _clear_screen
    call ra8875_console_cursor_show
    ret


; Get the number of columns for the text size.
; out: A = number of columns
; Destroys F. Preserves BC, DE, HL.
ra8875_console_get_columns:
    ld a,(RA8875_TEXT_SIZE)
    or a                            ; Z = normal size; A is then free, as ld keeps the flags
    ld a,RA8875_COLS
    ret z
    ld a,RA8875_COLS / 2
    ret


; Get the number of rows for the text size.
; out: A = number of rows
; Destroys F.
_rows:
    ld a,(RA8875_TEXT_SIZE)
    or a                            ; Z = normal size; A is then free, as ld keeps the flags
    ld a,RA8875_ROWS
    ret z
    ld a,RA8875_ROWS / 2
    ret


; Double HL at double size, as positions are twice as far apart.
; Destroys AF.
_double_if_large:
    ld a,(RA8875_TEXT_SIZE)
    or a
    ret z
    add hl,hl
    ret


; Set the text size, then clear the screen and put the cursor at the top left.
; The colours and the cursor's visibility are kept.
; in:  A = RA8875_TEXT_SIZE_NORMAL or RA8875_TEXT_SIZE_DOUBLE
; out: Z = ok, NZ = unknown size (nothing changed)
; Destroys A. Preserves BC, DE, HL.
ra8875_console_set_text_size:
    cp RA8875_TEXT_SIZE_DOUBLE + 1
    jr c,@known
    or 0xff                         ; set NZ = unknown size
    ret
@known:
    push bc
    ld (RA8875_TEXT_SIZE),a
    ; character size
    ld b,RA8875_FNCR1_X1
    or a
    jr z,@font
    ld b,RA8875_FNCR1_X2
@font:
    ld a,RA8875_FNCR1
    call ra8875_write_reg
    call _clear_screen
    pop bc
    cp a                            ; Z = ok
    ret


; Clear the screen to the background colour, unscrolled, with the cursor at the top left,
; and set up the BTE to clear rows of the current text size.
; Preserves all registers.
_clear_screen:
    push af
    push bc
    ; unscrolled
    ld b,0
    ld a,RA8875_VOFS0
    call ra8875_write_reg
    ld a,RA8875_VOFS1
    call ra8875_write_reg
    xor a
    ld (RA8875_SCROLL_TOP),a
    ; cursor at the top left
    ld (RA8875_CURSOR_COL),a
    ld (RA8875_CURSOR_ROW),a
    call ra8875_clear_window
    call _clear_row_init
    call _cursor_xy_position
    pop bc
    pop af
    ret


; send character in A to console
; Preserves all registers.
ra8875_console_putchar:
    push af
    ld a,(RA8875_CURSOR_VISIBLE)
    or a
    jr nz,@showing
    ; cursor hidden: just write
    pop af
    call _putchar
    ret
@showing:
    ; cursor showing: hide it while writing
    pop af
    call ra8875_console_cursor_hide
    call _putchar
    call ra8875_console_cursor_show
    ret


; Write the character in A, with the cursor hidden.
; Preserves all registers.
_putchar:
    push af
    push bc
    push de
    push hl
    cp CHAR_LF                  ; newline?
    jr z,_putchar_newline
    cp CHAR_CR                  ; carriage return? TODO - validate - do we need this?
    jr z,_putchar_newline
    cp CHAR_BS                  ; BS - backspace?
    jr z,_putchar_backspace
    cp CHAR_DEL                 ; DEL - backspace key on most terminals?
    jr z,_putchar_backspace
_putchar_printable:
    call ra8875_putchar         ; the RA8875 moves its write position on
    ld hl,RA8875_CURSOR_COL
    inc (hl)
    call ra8875_console_get_columns
    cp (hl)                     ; reached end of line?
    jr nz,_putchar_done
    ; yes: wrap to the next line
_putchar_newline:
    xor a
    ld (RA8875_CURSOR_COL),a
    call _advance_line
    jr _putchar_done
_putchar_backspace:
    ; if at start of line, nothing to do
    ld a,(RA8875_CURSOR_COL)
    or a
    jr z,_putchar_done
    ; move back one column, leaving the character there
    dec a
    ld (RA8875_CURSOR_COL),a
    call _cursor_xy_position
_putchar_done:
    ld a,b
    pop hl
    pop de
    pop bc
    pop af
    ret


; Set console cursor column. A = column (0..columns-1).
; Preserves all registers.
ra8875_console_cursor_x:
    ld (RA8875_CURSOR_COL),a
    call _cursor_xy_position
    ret


; Set console cursor row. A = logical row (0 = top of visible area, 0..rows-1).
; Converts logical row to physical row accounting for scroll_top.
; Preserves all registers.
ra8875_console_cursor_y:
    push af
    push bc
    ; convert logical row in A to physical: (scroll_top + A) % rows
    ld b,a
    call _rows
    ld c,a
    ld a,(RA8875_SCROLL_TOP)
    add a,b
    cp c
    jr c,_cursor_y_no_wrap
    sub c
_cursor_y_no_wrap:
    ld (RA8875_CURSOR_ROW),a
    call _cursor_xy_position
    pop bc
    pop af
    ret


; Advance cursor to the next row, scrolling if on the last visible row.
; Assumes RA8875_CURSOR_COL has already been reset to 0 by the caller.
; Sets the write position to the new row.
; Preserves all registers.
_advance_line:
    push af
    push bc
    push de
    push hl
    
    ; D = rows
    call _rows
    ld d,a

    ; last_visible = (scroll_top + rows - 1) % rows
    ; This calculates which physical row is currently at the bottom of the display — 
    ; the last visible row.
    ; For example, with 30 rows and scroll_top = 5, the last visible row is physical row 4
    ; (wrapping around the circular buffer: rows 5, 6, … 29, 0, 1, 2, 3, 4).
    ; The % ROWS is done with a conditional subtract rather than a true modulo — 
    ; this works because scroll_top is always in range [0, ROWS-1], 
    ; so scroll_top + (ROWS-1) can overshoot by at most ROWS-1, 
    ; meaning a single subtract is sufficient to bring it back in range.
    ; After this block, A holds the physical row number of the last visible (bottom) line, 
    ; which is then compared against the current cursor row to decide whether a scroll is needed.
    ld a,(RA8875_SCROLL_TOP)
    add a,d
    dec a
    cp d
    jr c,_al_no_wrap
    sub d
_al_no_wrap:
    ; A = last_visible physical row
    ld b,a
    ld a,(RA8875_CURSOR_ROW)
    cp b
    jr nz,_al_advance           ; not on last visible row: simple advance

    ; on last visible row: hardware scroll up one row
    ld a,(RA8875_SCROLL_TOP)
    ld c,a                      ; C = old scroll_top (becomes new cursor row)
    inc a
    cp d
    jr nz,_al_scroll_ok
    xor a
_al_scroll_ok:
    ld (RA8875_SCROLL_TOP),a    ; scroll_top = (old + 1) % rows

    ; VOFS = scroll_top * row height (fits in 9 bits, max 464)
    ld h,0
    ld l,a
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl                   ; HL = scroll_top * 16
    call _double_if_large       ; HL = scroll_top * 32 at double size
    ld a,RA8875_VOFS0
    ld b,l
    call ra8875_write_reg
    ld a,RA8875_VOFS1
    ld b,h
    call ra8875_write_reg

    ; cursor goes to old scroll_top (now the new bottom row)
    ld a,c
    ld (RA8875_CURSOR_ROW),a
    call _clear_row             ; clear the new bottom row
    call _cursor_xy_position    ; positions the RA8875 at col 0 of the new row
    jr _al_done

_al_advance:
    ; advance cursor_row by one (wraps mod rows)
    ld a,(RA8875_CURSOR_ROW)
    inc a
    cp d
    jr nz,_al_set_row
    xor a
_al_set_row:
    ld (RA8875_CURSOR_ROW),a
    call _cursor_xy_position

_al_done:
    pop hl
    pop de
    pop bc
    pop af
    ret


; Set the BTE registers that are the same each time _clear_row is called: a solid fill
; from x = 0, the screen's width and one row high. The RA8875 keeps them between fills,
; so they are only set when the text size is. Any other use of the BTE has to call this
; afterwards.
; Preserves all registers.
_clear_row_init:
    push af
    push bc
    push hl
    ld b,0
    ld a,RA8875_HDBE0
    call ra8875_write_reg
    ld a,RA8875_HDBE1
    call ra8875_write_reg
    ld a,RA8875_BEWR0
    ld b,RA8875_SCREEN_W & 0xff     ; RA8875_SCREEN_W low byte
    call ra8875_write_reg
    ld a,RA8875_BEWR1
    ld b,RA8875_SCREEN_W / 0x100    ; RA8875_SCREEN_W high byte
    call ra8875_write_reg
    ld hl,RA8875_CHAR_H
    call _double_if_large
    ld a,RA8875_BEHR0
    ld b,l
    call ra8875_write_reg
    ld a,RA8875_BEHR1
    ld b,h
    call ra8875_write_reg
    ld a,RA8875_BECR1
    ld b,RA8875_BECR1_SOLID_FILL
    call ra8875_write_reg
    pop hl
    pop bc
    pop af
    ret


; Clear the cursor's row (RA8875_CURSOR_ROW, in display memory) across the whole
; screen to the background colour, with a BTE solid fill. _clear_row_init sets the rest
; of the fill's registers. Call with the cursor hidden, and set the text write position
; afterwards.
; Preserves all registers.
_clear_row:
    push af
    push bc
    push hl
    ; the BTE only works in graphics mode
    ld a,RA8875_MWCR0
    ld b,RA8875_MWCR0_GFXMODE
    call ra8875_write_reg
    ; a solid fill is in the foreground colour
    ld a,(RA8875_BG_COLOUR)
    call ra8875_set_foreground_colour
    ; destination y = row * 16, twice that at double size
    ld a,(RA8875_CURSOR_ROW)
    ld h,0
    ld l,a
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl                   ; HL = row * 16 (RA8875_CHAR_H)
    call _double_if_large
    ld a,RA8875_VDBE0
    ld b,l
    call ra8875_write_reg
    ld a,RA8875_VDBE1
    ld b,h                      ; bit 7 = 0: layer 1
    call ra8875_write_reg
    ; fill, and wait: the datasheet says not to write other registers while the BTE is busy
    ld a,RA8875_BECR0
    ld b,RA8875_BECR0_START
    call ra8875_write_reg
@wait:
    ld a,RA8875_BECR0
    call ra8875_read_reg
    and RA8875_BECR0_BUSY
    jr nz,@wait
    ; back to text mode, in the text colour
    ld a,RA8875_MWCR0
    ld b,_MWCR0_CURSOR_OFF
    call ra8875_write_reg
    ld a,(RA8875_FG_COLOUR)
    call ra8875_set_foreground_colour
    pop hl
    pop bc
    pop af
    ret


; Set the write position for the cursor's column and row: (col * 8, row * 16) pixels,
; twice that at double size. The row is the one in display memory, for writing text, or
; while the cursor is showing, the one on the screen.
; Preserves all registers.
_cursor_xy_position:
    push af
    push bc
    push hl
    ld a,(RA8875_CURSOR_ROW)
    ld b,a                      ; B = row in display memory
    ld a,(RA8875_CURSOR_VISIBLE)
    or a
    jr z,@set
    ; screen row = (cursor_row - scroll_top) mod rows
    ld a,(RA8875_SCROLL_TOP)
    ld c,a
    ld a,b
    sub c
    ld b,a
    jr nc,@set
    call _rows
    add a,b
    ld b,a
@set:
    ld h,0
    ld l,b
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl                   ; HL = row * 16 (RA8875_CHAR_H)
    call _double_if_large
    call ra8875_cursor_y
    ld a,(RA8875_CURSOR_COL)
    ld h,0
    ld l,a
    add hl,hl
    add hl,hl
    add hl,hl                   ; HL = cursor_col * 8 (RA8875_CHAR_W)
    call _double_if_large
    call ra8875_cursor_x
    pop hl
    pop bc
    pop af
    ret


; Show the cursor.
; Preserves all registers.
ra8875_console_cursor_show:
    push af
    push bc
    ld a,1
    ld (RA8875_CURSOR_VISIBLE),a
    call _cursor_xy_position    ; for the cursor
    ld a,RA8875_MWCR0
    ld b,_MWCR0_CURSOR_ON
    call ra8875_write_reg
    pop bc
    pop af
    ret


; Hide the cursor. Writing to the console is faster while it is hidden.
; Preserves all registers.
ra8875_console_cursor_hide:
    push af
    push bc
    ld a,RA8875_MWCR0
    ld b,_MWCR0_CURSOR_OFF
    call ra8875_write_reg
    xor a
    ld (RA8875_CURSOR_VISIBLE),a
    call _cursor_xy_position    ; for text
    pop bc
    pop af
    ret


; Set the cursor's shape. Can be called whether or not the cursor is showing.
; in: A = RA8875_CURSOR_BLOCK or RA8875_CURSOR_UNDERLINE
; Preserves all registers.
ra8875_console_set_cursor_shape:
    push af
    push bc
    ld b,a
    ld a,RA8875_CURVS
    call ra8875_write_reg
    pop bc
    pop af
    ret


; Set console background colour.
; A = colour index (RA8875_COL_*). Updates RAM and hardware register.
; Preserves all registers.
ra8875_console_set_background_colour:
    ld (RA8875_BG_COLOUR),a
    call ra8875_set_background_colour
    ret
