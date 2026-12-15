;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;
; RA8875 console layer
;
; Implements a scrolling text console on top of the RA8875 text rendering
; hardware. Tracks cursor position and scroll state in RAM, draws a software
; block cursor, and handles scrolling via the RA8875 vertical offset register.
;
; Public interface:
;   ra8875_console_init              - initialise state; call after ra8875_initialise
;   ra8875_console_set_text_size     - set the text size (RA8875_TEXT_SIZE_*) in A, and clear the screen
;   ra8875_console_get_columns       - get the number of columns in A
;   ra8875_console_putchar           - write character in A to console
;   ra8875_console_puts              - write zero-terminated string pointed to by HL
;   ra8875_console_cursor_x          - set cursor column to A (0..columns-1)
;   ra8875_console_cursor_y          - set cursor row to A (0..rows-1, logical)
;   ra8875_console_set_cursor_colour - set cursor colour (RA8875_COL_*); redraws if visible
;   ra8875_console_cursor_show       - make software cursor visible
;   ra8875_console_cursor_hide       - hide software cursor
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

    EXTERN ra8875_putchar
    EXTERN ra8875_cursor_x
    EXTERN ra8875_cursor_y
    EXTERN ra8875_write_reg
    EXTERN ra8875_read_reg
    EXTERN ra8875_clear_window
    EXTERN ra8875_set_foreground_colour

    EXTERN RA8875_RAMSTART

    PUBLIC ra8875_console_set_cursor_colour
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
    RA8875_CURSOR_COLOUR  equ RA8875_RAMSTART + RA8875_CURSOR_COLOUR_OFS
    RA8875_BG_COLOUR      equ RA8875_RAMSTART + RA8875_BG_COLOUR_OFS
    RA8875_TEXT_SIZE      equ RA8875_RAMSTART + RA8875_TEXT_SIZE_OFS
    RA8875_FG_COLOUR      equ RA8875_RAMSTART + RA8875_FG_COLOUR_OFS


; Initialise RA8875 console state.
; Hides hardware cursor, sets normal size and green on black, then clears the screen
; with the cursor at the top left. Call ra8875_initialise first.
ra8875_console_init:
    ; hide hardware cursor - software cursor used instead
    ld a,RA8875_MWCR0
    call ra8875_read_reg
    and ~RA8875_MWCR0_CURSOR
    ld b,a
    ld a,RA8875_MWCR0
    call ra8875_write_reg
    ; black background: the screen is cleared to it
    ld a,RA8875_COL_BLACK
    call ra8875_console_set_background_colour
    ; normal size
    ld a,RA8875_TEXT_SIZE_NORMAL
    ld (RA8875_TEXT_SIZE),a
    ld a,RA8875_FNCR1
    ld b,RA8875_FNCR1_X1
    call ra8875_write_reg
    ld a,1
    ld (RA8875_CURSOR_VISIBLE),a
    ; set cursor and text colour to green
    ld a,RA8875_COL_GREEN
    ld (RA8875_CURSOR_COLOUR),a
    ld (RA8875_FG_COLOUR),a
    call ra8875_set_foreground_colour
    call _clear_screen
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


; Clear the screen to the background colour, unscrolled, and draw the cursor at the
; top left.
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
    call _draw_cursor
    pop bc
    pop af
    ret


; send character in A to console
ra8875_console_putchar:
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
    ; character overwrites software cursor at current position; RA8875 auto-advances
_putchar_printable:
    call ra8875_putchar
    ld hl,RA8875_CURSOR_COL
    inc (hl)
    call ra8875_console_get_columns
    cp (hl)                     ; reached end of line?
    jr z,_putchar_line_wrap
    call _draw_cursor
    jr _putchar_done
_putchar_line_wrap:
    ; implicit wrap: typed character already overwrote cursor, no erase needed
    xor a
    ld (RA8875_CURSOR_COL),a
    call _advance_line
    jr _putchar_done
_putchar_newline:
    ; erase software cursor with a space before moving to next line
    ld a,' '
    call ra8875_putchar
    xor a
    ld (RA8875_CURSOR_COL),a
    call _advance_line
    jr _putchar_done
_putchar_backspace:
    ; if at start of line, nothing to do
    ld a,(RA8875_CURSOR_COL)
    or a
    jr z,_putchar_done
    ; erase the cursor block at current position
    call _erase_cursor
    ; move back one column
    ld a,(RA8875_CURSOR_COL)
    dec a
    ld (RA8875_CURSOR_COL),a
    ; draw cursor at new position, overwriting the previous character
    call _draw_cursor
    jr _putchar_done
_putchar_done:
    ld a,b
    pop hl
    pop de
    pop bc
    pop af
    ret


; Set console cursor column. A = column (0..columns-1).
; Erases the cursor at the current position, updates the column, redraws.
; Preserves all registers.
ra8875_console_cursor_x:
    call _erase_cursor
    ld (RA8875_CURSOR_COL),a
    call _draw_cursor
    ret


; Set console cursor row. A = logical row (0 = top of visible area, 0..rows-1).
; Converts logical row to physical row accounting for scroll_top.
; Erases the cursor at the current position, updates the row, redraws.
; Preserves all registers.
ra8875_console_cursor_y:
    push af
    push bc
    call _erase_cursor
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
    call _draw_cursor
    pop bc
    pop af
    ret


; Advance cursor to the next row, scrolling if on the last visible row.
; Assumes RA8875_CURSOR_COL has already been reset to 0 by the caller.
; Draws the software cursor at the new position.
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
    call _draw_cursor           ; positions the RA8875 at col 0 of the new row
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
    call _draw_cursor

_al_done:
    pop hl
    pop de
    pop bc
    pop af
    ret


; Clear the cursor's row (RA8875_CURSOR_ROW, in display memory) across the whole
; screen to the background colour, with a BTE solid fill. Set the text write position
; afterwards.
; Preserves all registers.
_clear_row:
    push af
    push bc
    push hl
    ; the BTE only works in graphics mode
    ld a,RA8875_MWCR0
    call ra8875_read_reg
    push af                     ; MWCR0 as it was, to go back to text mode after
    ld b,RA8875_MWCR0_GFXMODE
    ld a,RA8875_MWCR0
    call ra8875_write_reg
    ; a solid fill is in the foreground colour
    ld a,(RA8875_BG_COLOUR)
    call ra8875_set_foreground_colour
    ; destination x = 0, y = row * 16, twice that at double size
    ld b,0
    ld a,RA8875_HDBE0
    call ra8875_write_reg
    ld a,RA8875_HDBE1
    call ra8875_write_reg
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
    ; the screen's width, one row high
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
    ; fill, and wait: the datasheet says not to write other registers while the BTE is busy
    ld a,RA8875_BECR1
    ld b,RA8875_BECR1_SOLID_FILL
    call ra8875_write_reg
    ld a,RA8875_BECR0
    ld b,RA8875_BECR0_START
    call ra8875_write_reg
@wait:
    ld a,RA8875_BECR0
    call ra8875_read_reg
    and RA8875_BECR0_BUSY
    jr nz,@wait
    ; back to text mode, in the text colour
    pop af
    ld b,a
    ld a,RA8875_MWCR0
    call ra8875_write_reg
    ld a,(RA8875_FG_COLOUR)
    call ra8875_set_foreground_colour
    pop hl
    pop bc
    pop af
    ret


; Position RA8875 text cursor at (RA8875_CURSOR_COL * 8, RA8875_CURSOR_ROW * 16) pixels,
; twice that at double size.
; Preserves all registers.
_cursor_xy_position:
    push af
    push hl
    ld a,(RA8875_CURSOR_COL)
    ld h,0
    ld l,a
    add hl,hl
    add hl,hl
    add hl,hl                   ; HL = cursor_col * 8 (RA8875_CHAR_W)
    call _double_if_large
    call ra8875_cursor_x
    ld a,(RA8875_CURSOR_ROW)
    ld h,0
    ld l,a
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl                   ; HL = cursor_row * 16 (RA8875_CHAR_H)
    call _double_if_large
    call ra8875_cursor_y
    pop hl
    pop af
    ret


; Erase software cursor at current (RA8875_CURSOR_ROW, RA8875_CURSOR_COL).
; Writes a space with the stored background colour.
; Preserves all registers.
_erase_cursor:
    push af
    ld a,(RA8875_CURSOR_VISIBLE)
    or a
    jr z,_erase_cursor_done     ; cursor hidden: nothing to erase
    call _cursor_xy_position
    ld a,(RA8875_BG_COLOUR)
    call ra8875_set_background_colour
    ld a,' '
    call ra8875_putchar
    call _cursor_xy_position    ; reposition: putchar advanced the RA8875 cursor
_erase_cursor_done:
    pop af
    ret


; Draw software cursor at current (RA8875_CURSOR_ROW, RA8875_CURSOR_COL).
; Solid block: writes space with RA8875_CURSOR_COLOUR background.
; Positions RA8875 cursor, writes space, then repositions (putchar advances cursor).
; Preserves all registers.
_draw_cursor:
    push af
    push bc
    call _cursor_xy_position    ; always reposition RA8875 cursor for subsequent writes
    ld a,(RA8875_CURSOR_VISIBLE)
    or a
    jr z,_draw_cursor_done      ; cursor hidden: skip visual rendering
    ld a,(RA8875_CURSOR_COLOUR)
    call ra8875_set_background_colour
    ld a,' '
    call ra8875_putchar
    ; restore background to stored colour
    ld a,(RA8875_BG_COLOUR)
    call ra8875_set_background_colour
    call _cursor_xy_position    ; reposition: putchar advanced the RA8875 cursor
_draw_cursor_done:
    pop bc
    pop af
    ret


; Set cursor colour and redraw cursor if visible.
; A = colour index (RA8875_COL_*). Independent of cursor visibility.
; Preserves all registers.
ra8875_console_set_cursor_colour:
    ld (RA8875_CURSOR_COLOUR),a
    push af
    ld a,(RA8875_CURSOR_VISIBLE)
    or a
    jr z,_set_cursor_colour_done
    call _draw_cursor
_set_cursor_colour_done:
    pop af
    ret


; Set console background colour.
; A = colour index (RA8875_COL_*). Updates RAM and hardware register.
; Preserves all registers.
ra8875_console_set_background_colour:
    ld (RA8875_BG_COLOUR),a
    call ra8875_set_background_colour
    ret


; Hide software cursor. Erases cursor block at current position.
; No input. Preserves all registers.
ra8875_console_cursor_hide:
    push af
    call _erase_cursor
    xor a
    ld (RA8875_CURSOR_VISIBLE),a
    pop af
    ret


; Show software cursor. Draws cursor block at current position.
; No input. Preserves all registers.
ra8875_console_cursor_show:
    push af
    ld a,1
    ld (RA8875_CURSOR_VISIBLE),a
    call _draw_cursor
    pop af
    ret
