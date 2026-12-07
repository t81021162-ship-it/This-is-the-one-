; =============================================================
;  GooberOS - 16-bit real-mode graphical desktop (NASM, flat binary)
;  gui/gui_os.asm
;
;  Build : nasm -f bin -I. gui/gui_os.asm -o gui/gui_os.bin
;  Image : 8192 bytes = 16 sectors. Sector 1 is the boot sector
;          (0xAA55 at offset 510). Sectors 2-16 are read by BIOS
;          int 13h (ah=02h) into 0x0000:0x7E00 (all on track 0).
;
;  Features
;    - PS/2 mouse (8042 aux port, polled) plus keyboard control
;    - Setup screen -> 8-second fake install bar -> INSTALL / SKIP
;    - Desktop with a Notepad icon and a working Notepad window
; =============================================================

[BITS 16]
[ORG 0x7C00]

%define IMAGE_BYTES     8192        ; total binary size (16 sectors)
%define EXTRA_SECTORS   15          ; sectors 2..16, loaded at 0x7E00
%define PAL_ENTRIES     24
%define ANIM_TICKS      146         ; BIOS ticks (18.2/s) = about 8 seconds

%define CURSOR_W        12
%define CURSOR_H        17
%define CURSOR_MAX_X   (320 - CURSOR_W)
%define CURSOR_MAX_Y   (200 - CURSOR_H)
%define CURSOR_STEP     4

; setup screen button
%define BTN_X           92
%define BTN_Y           84
%define BTN_W           136
%define BTN_H           20

; choose screen buttons (INSTALL / SKIP)
%define BTN_I_X         56
%define BTN_S_X         160
%define BTN_CY          94
%define BTN_CW          80
%define BTN_CH          20

; desktop Notepad icon (hit area covers icon and label)
%define ICON_HX         14
%define ICON_HY         20
%define ICON_HW         56
%define ICON_HH         44

; Notepad window
%define NPX             70
%define NPY             20
%define NPW             240
%define NPH             156
%define NP_TX           80          ; text origin
%define NP_TY           44
%define NP_COLS         27          ; characters per line
%define NP_LINES        12          ; visible lines
%define NP_MAX          500         ; buffer capacity
%define NP_BUF          0x0600      ; text buffer (0x0600-0x07FF)

; Palette indices (programmed in set_palette)
%define C_BLACK         0
%define C_WHITE         1
%define C_FACE          2
%define C_SHADOW        3
%define C_DARK          4
%define C_NAVY          5
%define C_BLUE          6
%define C_GREEN         8
%define C_YELLOW        10
%define C_HOVER         15
%define C_TEAL          16          ; 16..23 = desktop gradient

; screens
%define SCR_SETUP       0
%define SCR_PROGRESS    1
%define SCR_CHOOSE      2
%define SCR_DESKTOP     3

; ---- helper macros -------------------------------------------
%macro RECT 5                       ; x, y, w, h, colour
    mov bx, %1
    mov cx, %2
    mov dx, %3
    mov si, %4
    mov al, %5
    call fill
%endmacro

%macro BEVEL 6                      ; x, y, w, h, highlight, shadow
    mov bx, %1
    mov cx, %2
    mov dx, %3
    mov si, %4
    mov ah, %5
    mov al, %6
    call bevel
%endmacro

%macro TEXT 4                       ; x, y, colour, string label
    mov bx, %1
    mov cx, %2
    mov al, %3
    mov si, %4
    call draw_str
%endmacro

%macro HIT 4                        ; x, y, w, h -> AL=1 if pointer tip inside
    mov bx, %1
    mov cx, %2
    mov dx, %3
    mov si, %4
    call hit_rect
%endmacro

; =============================================================
;  STAGE 1 : boot sector (must stay within 510 bytes)
; =============================================================
boot:
    jmp 0x0000:boot_init

boot_init:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00
    sti
    mov [boot_drive], dl            ; BIOS passes boot drive in DL

    xor ah, ah                      ; reset disk system
    int 0x13

    mov ax, 0x0200 | EXTRA_SECTORS  ; ah=02h read, al=sector count
    mov bx, 0x7E00                  ; ES:BX = 0000:7E00
    mov cx, 0x0002                  ; CH=cyl 0, CL=sector 2
    mov dh, 0x00                    ; head 0
    mov dl, [boot_drive]
    int 0x13
    jc disk_fail
    cmp al, EXTRA_SECTORS
    jne disk_fail

    jmp 0x0000:stage2

disk_fail:
    mov si, msg_disk
.print:
    lodsb
    test al, al
    jz .hang
    mov ah, 0x0E
    mov bh, 0x00
    int 0x10
    jmp .print
.hang:
    cli
    hlt
    jmp .hang

msg_disk    db "DISK READ ERROR", 0
boot_drive  db 0

times 510 - ($ - $$) db 0
dw 0xAA55

; =============================================================
;  STAGE 2 : loaded to 0x0000:0x7E00 (sectors 2..16)
; =============================================================
stage2:
    mov ax, 0x0013                  ; VGA mode 13h: 320x200, 256 colours
    int 0x10

    mov ax, 0x1130                  ; get BIOS 8x8 ROM font pointer
    mov bh, 0x03
    int 0x10
    mov [font_seg], es
    mov [font_off], bp

    mov ax, 0xA000                  ; draw straight into VGA memory
    mov es, ax

    call set_palette
    call mouse_init

    mov word [cursor_x], 150
    mov word [cursor_y], 96
    mov byte [dirty], 1
    sti

; Busy loop on purpose: the 8042 holds only one mouse byte at a time,
; so the loop must poll the mouse constantly rather than sleep.
main_loop:
    call mouse_poll
    cmp byte [mouse_click], 0
    je .no_click
    mov byte [mouse_click], 0
    call on_click
.no_click:
    call update_anim
    cmp byte [dirty], 0
    je .keys
    mov byte [dirty], 0
    call draw_scene
.keys:
    mov ah, 0x01                    ; int 16h ah=01h: key waiting? (ZF=0)
    int 0x16
    jz main_loop
    xor ah, ah                      ; int 16h ah=00h: read key
    int 0x16                        ; AL=ASCII (0 for arrows), AH=scan
    call handle_key
    jmp main_loop

; =============================================================
;  PS/2 MOUSE (8042 auxiliary port, polled)
; =============================================================

; wait until the 8042 input buffer is empty
kbd_wait_in:
    mov cx, 0xFFFF
.w:
    in al, 0x64
    test al, 0x02
    jz .ok
    loop .w
.ok:
    ret

; wait until the 8042 output buffer has data
kbd_wait_out:
    mov cx, 0xFFFF
.w:
    in al, 0x64
    test al, 0x01
    jnz .ok
    loop .w
.ok:
    ret

; AL = byte to send to the mouse; waits for and discards the ACK
mouse_cmd:
    push ax
    call kbd_wait_in
    mov al, 0xD4                    ; route next byte to the aux device
    out 0x64, al
    call kbd_wait_in
    pop ax
    out 0x60, al
    call kbd_wait_out
    in al, 0x60
    ret

mouse_init:
    call kbd_wait_in
    mov al, 0xA8                    ; enable aux (mouse) port
    out 0x64, al

    call kbd_wait_in
    mov al, 0x20                    ; read controller command byte
    out 0x64, al
    call kbd_wait_out
    in al, 0x60
    and al, 0xDD                    ; clear aux IRQ12 (we poll) and aux disable
    mov bl, al
    call kbd_wait_in
    mov al, 0x60                    ; write controller command byte
    out 0x64, al
    call kbd_wait_in
    mov al, bl
    out 0x60, al

    mov al, 0xF6                    ; set defaults
    call mouse_cmd
    mov al, 0xF4                    ; enable data reporting
    call mouse_cmd
    ret

; Read every complete 3-byte packet currently waiting in the 8042
mouse_poll:
.next:
    in al, 0x64
    mov ah, al
    and ah, 0x21                    ; bit0 = output full, bit5 = from mouse
    cmp ah, 0x21
    jne .done
    in al, 0x60
    mov bx, [mouse_idx]
    test bx, bx
    jnz .store
    test al, 0x08                   ; byte 0 always has bit 3 set
    jz .next                        ; out of sync: drop the byte
.store:
    mov [mouse_pkt + bx], al
    inc word [mouse_idx]
    cmp word [mouse_idx], 3
    jb .next
    mov word [mouse_idx], 0
    call mouse_packet
    jmp .next
.done:
    ret

; Apply one 3-byte packet: move the pointer, detect a left-button press
mouse_packet:
    mov al, [mouse_pkt]
    mov ah, al
    and ah, 0x01                    ; left button now
    mov bl, [mouse_btn]             ; left button before
    mov [mouse_btn], ah
    test ah, ah
    jz .moved
    test bl, bl
    jnz .moved
    mov byte [mouse_click], 1       ; press edge
.moved:
    mov al, [mouse_pkt + 1]
    cbw
    mov bx, ax                      ; dx (right = positive)
    mov al, [mouse_pkt + 2]
    cbw
    neg ax                          ; PS/2 y is up-positive; screen y is down
    mov cx, ax
    call move_cursor
    ret

; =============================================================
;  INPUT HANDLING
; =============================================================

; AL = ASCII (0 for extended keys), AH = scan code
handle_key:
    cmp byte [np_open], 0
    je .nav
    jmp np_key
.nav:
    cmp al, 0
    jne .ascii
    cmp ah, 0x48
    je .up
    cmp ah, 0x50
    je .down
    cmp ah, 0x4B
    je .left
    cmp ah, 0x4D
    je .right
    ret
.ascii:
    cmp al, 0x0D                    ; Enter
    je .act
    cmp al, 0x20                    ; Space
    je .act
    or al, 0x20                     ; fold to lower case
    cmp al, 'w'
    je .up
    cmp al, 's'
    je .down
    cmp al, 'a'
    je .left
    cmp al, 'd'
    je .right
    cmp al, 'n'
    je .open_np
    ret
.up:
    mov bx, 0
    mov cx, -CURSOR_STEP
    jmp move_cursor
.down:
    mov bx, 0
    mov cx, CURSOR_STEP
    jmp move_cursor
.left:
    cmp byte [screen], SCR_CHOOSE
    je .toggle
    mov bx, -CURSOR_STEP
    mov cx, 0
    jmp move_cursor
.right:
    cmp byte [screen], SCR_CHOOSE
    je .toggle
    mov bx, CURSOR_STEP
    mov cx, 0
    jmp move_cursor
.toggle:
    xor byte [sel], 1
    mov byte [dirty], 1
    ret
.act:
    jmp activate
.open_np:
    cmp byte [screen], SCR_DESKTOP
    jne .ret
    mov byte [np_open], 1
    mov byte [dirty], 1
.ret:
    ret

; Enter/Space: start the install, or confirm the choice
activate:
    cmp byte [screen], SCR_SETUP
    jne .not_setup
    HIT BTN_X, BTN_Y, BTN_W, BTN_H
    test al, al
    jz .r
    jmp start_install
.not_setup:
    cmp byte [screen], SCR_CHOOSE
    jne .r
    jmp go_desktop
.r:
    ret

; Mouse click at the pointer tip
on_click:
    cmp byte [screen], SCR_SETUP
    je .setup
    cmp byte [screen], SCR_CHOOSE
    je .choose
    cmp byte [screen], SCR_DESKTOP
    je .desktop
    ret                             ; progress screen: nothing to click
.setup:
    HIT BTN_X, BTN_Y, BTN_W, BTN_H
    test al, al
    jz .ret
    jmp start_install
.choose:
    mov byte [sel], 0
    HIT BTN_I_X, BTN_CY, BTN_CW, BTN_CH
    test al, al
    jnz .go
    mov byte [sel], 1
    HIT BTN_S_X, BTN_CY, BTN_CW, BTN_CH
    test al, al
    jz .ret
.go:
    jmp go_desktop
.desktop:
    cmp byte [np_open], 0
    jne .np_click
    HIT ICON_HX, ICON_HY, ICON_HW, ICON_HH
    test al, al
    jz .ret
    mov byte [np_open], 1
    mov byte [dirty], 1
    ret
.np_click:
    HIT NPX + NPW - 16, NPY + 4, 12, 10     ; close button
    test al, al
    jz .ret
    mov byte [np_open], 0
    mov byte [dirty], 1
.ret:
    ret

start_install:
    mov byte [screen], SCR_PROGRESS
    mov byte [dirty], 1
    mov word [last_elapsed], 0xFFFF
    xor ah, ah
    int 0x1A                        ; CX:DX = BIOS tick count
    mov [tick_start], dx
    ret

; Fake install progress; moves to the INSTALL / SKIP choice at 8 seconds
update_anim:
    cmp byte [screen], SCR_PROGRESS
    jne .ret
    xor ah, ah
    int 0x1A
    mov ax, dx
    sub ax, [tick_start]            ; elapsed ticks (wraps correctly)
    cmp ax, ANIM_TICKS
    jae .finish
    cmp ax, [last_elapsed]
    je .ret
    mov [last_elapsed], ax
    mov cx, ax
    mov bx, 100
    mul bx
    mov bx, ANIM_TICKS
    div bx
    mov [pct], al                   ; percent 0..99
    mov ax, cx
    mov bx, 206
    mul bx
    mov bx, ANIM_TICKS
    div bx
    mov [bar_w], ax                 ; bar width in pixels
    mov byte [dirty], 1
    ret
.finish:
    mov byte [screen], SCR_CHOOSE
    mov byte [sel], 0
    mov byte [dirty], 1
.ret:
    ret

; sel 0 = INSTALL (installed = 1), sel 1 = SKIP (installed = 0)
go_desktop:
    mov al, [sel]
    xor al, 1
    mov [installed], al
    mov byte [screen], SCR_DESKTOP
    mov byte [dirty], 1
    ret

; BX=x, CX=y, DX=w, SI=h -> AL=1 if the pointer tip is inside the rectangle
hit_rect:
    mov ax, [cursor_x]
    cmp ax, bx
    jl .no
    add bx, dx
    cmp ax, bx
    jge .no
    mov ax, [cursor_y]
    cmp ax, cx
    jl .no
    add cx, si
    cmp ax, cx
    jge .no
    mov al, 1
    ret
.no:
    xor al, al
    ret

; BX = dx, CX = dy (signed). Clamps the pointer to the screen.
move_cursor:
    mov byte [dirty], 1
    add [cursor_x], bx
    add [cursor_y], cx
    cmp word [cursor_x], 0
    jge .x_lo_ok
    mov word [cursor_x], 0
.x_lo_ok:
    cmp word [cursor_x], CURSOR_MAX_X
    jle .x_hi_ok
    mov word [cursor_x], CURSOR_MAX_X
.x_hi_ok:
    cmp word [cursor_y], 0
    jge .y_lo_ok
    mov word [cursor_y], 0
.y_lo_ok:
    cmp word [cursor_y], CURSOR_MAX_Y
    jle .y_hi_ok
    mov word [cursor_y], CURSOR_MAX_Y
.y_hi_ok:
    ret

; =============================================================
;  NOTEPAD
; =============================================================

; Typing while Notepad has focus. AL = ASCII.
np_key:
    cmp al, 0
    je .ret
    cmp al, 0x1B                    ; Esc closes Notepad (text is kept)
    jne .not_esc
    mov byte [np_open], 0
    mov byte [dirty], 1
    ret
.not_esc:
    cmp al, 0x08                    ; Backspace
    jne .not_bs
    cmp word [np_len], 0
    je .ret
    dec word [np_len]
    jmp .changed
.not_bs:
    cmp al, 0x0D                    ; Enter -> newline
    jne .not_cr
    mov al, 0x0A
    jmp .insert
.not_cr:
    cmp al, 0x20
    jb .ret
    cmp al, 0x7E
    ja .ret
.insert:
    cmp word [np_len], NP_MAX
    jae .ret
    mov bx, [np_len]
    mov [NP_BUF + bx], al
    inc word [np_len]
.changed:
    mov byte [dirty], 1
.ret:
    ret

; Walk the buffer with word wrap. np_mode 0 = count lines (sets np_last),
; np_mode 1 = draw the visible part, scrolled to the caret.
np_walk:
    mov word [np_idx], 0
    mov word [np_line], 0
    mov word [np_col], 0
.loop:
    mov bx, [np_idx]
    cmp bx, [np_len]
    jae .end
    mov al, [NP_BUF + bx]
    cmp al, 0x0A
    jne .char
    inc word [np_line]
    mov word [np_col], 0
    jmp .next
.char:
    cmp word [np_col], NP_COLS
    jb .fits
    inc word [np_line]
    mov word [np_col], 0
.fits:
    cmp byte [np_mode], 0
    je .advance
    call np_draw_char
.advance:
    inc word [np_col]
.next:
    inc word [np_idx]
    jmp .loop
.end:
    mov ax, [np_line]
    mov [np_last], ax
    cmp byte [np_mode], 0
    je .ret
    mov al, '_'                     ; caret
    call np_draw_char
.ret:
    ret

; AL = character at (np_col, np_line), scrolled by np_skip
np_draw_char:
    push ax
    mov ax, [np_line]
    sub ax, [np_skip]
    jl .drop
    cmp ax, NP_LINES
    jae .drop
    mov dx, ax                      ; y = TY + row * 10
    mov cx, ax
    shl cx, 3
    shl dx, 1
    add cx, dx
    add cx, NP_TY
    mov bx, [np_col]                ; x = TX + col * 8
    shl bx, 3
    add bx, NP_TX
    pop ax
    call draw_char
    ret
.drop:
    pop ax
    ret

; Draws the Notepad text area (two passes: count, then draw)
np_draw_text:
    mov byte [np_mode], 0
    call np_walk
    mov word [np_skip], 0
    mov ax, [np_last]
    cmp ax, NP_LINES - 1
    jbe .no_skip
    sub ax, NP_LINES - 1
    mov [np_skip], ax
.no_skip:
    mov byte [text_color], C_BLACK
    mov byte [np_mode], 1
    call np_walk
    ret

draw_notepad:
    RECT NPX + 4, NPY + 4, NPW, NPH, C_DARK        ; drop shadow
    RECT NPX, NPY, NPW, NPH, C_FACE
    BEVEL NPX, NPY, NPW, NPH, C_WHITE, C_DARK
    RECT NPX + 3, NPY + 3, NPW - 6, 12, C_NAVY     ; title bar
    TEXT NPX + 7, NPY + 5, C_WHITE, str_np_title
    BEVEL NPX + NPW - 16, NPY + 4, 12, 10, C_WHITE, C_DARK
    RECT NPX + NPW - 15, NPY + 5, 10, 8, C_FACE
    TEXT NPX + NPW - 13, NPY + 5, C_BLACK, str_x   ; close button
    BEVEL NPX + 6, NPY + 20, NPW - 12, NPH - 26, C_DARK, C_WHITE
    RECT NPX + 7, NPY + 21, NPW - 14, NPH - 28, C_WHITE
    call np_draw_text
    ret

; =============================================================
;  DRAWING PRIMITIVES
; =============================================================

; fill : AL=colour, BX=x, CX=y, DX=width, SI=height (height >= 1)
;        Preserves AX, BX, CX, DX, SI.
fill:
    push ax
    mov di, cx
    shl di, 6                       ; y * 64
    mov ax, cx
    shl ax, 8                       ; y * 256
    add di, ax                      ; y * 320
    add di, bx                      ; + x
    pop ax                          ; AL = colour again
    push bx
    push cx
    push dx
    push si
.row:
    mov cx, dx
    rep stosb                       ; ES:DI <- AL, CX times
    add di, 320
    sub di, dx                      ; next row, same start column
    dec si
    jnz .row
    pop si
    pop dx
    pop cx
    pop bx
    ret

; bevel : BX=x, CX=y, DX=w, SI=h, AH=highlight colour, AL=shadow colour
bevel:
    mov [bv_x], bx
    mov [bv_y], cx
    mov [bv_w], dx
    mov [bv_h], si
    mov [bv_hi], ah
    mov [bv_lo], al

    mov al, [bv_hi]                 ; top edge
    mov bx, [bv_x]
    mov cx, [bv_y]
    mov dx, [bv_w]
    mov si, 1
    call fill

    mov al, [bv_hi]                 ; left edge
    mov bx, [bv_x]
    mov cx, [bv_y]
    mov dx, 1
    mov si, [bv_h]
    call fill

    mov al, [bv_lo]                 ; bottom edge
    mov bx, [bv_x]
    mov cx, [bv_y]
    add cx, [bv_h]
    dec cx
    mov dx, [bv_w]
    mov si, 1
    call fill

    mov al, [bv_lo]                 ; right edge
    mov bx, [bv_x]
    add bx, [bv_w]
    dec bx
    mov cx, [bv_y]
    mov dx, 1
    mov si, [bv_h]
    call fill
    ret

; draw_str : DS:SI=zero-terminated string, BX=x, CX=y, AL=colour
draw_str:
    mov [text_color], al
.next:
    lodsb
    test al, al
    jz .done
    call draw_char
    add bx, 8
    jmp .next
.done:
    ret

; draw_char : AL=character, BX=x, CX=y, colour in [text_color]
;   Glyph comes from the BIOS 8x8 ROM font (DS temporarily = font segment).
;   Set bits are plotted at ES:DI; clear bits are transparent.
;   Preserves all registers.
draw_char:
    push ds
    push si
    push di
    push ax
    push bx
    push cx
    push dx
    push bp
    mov dl, [text_color]
    xor ah, ah
    shl ax, 3                       ; char * 8
    add ax, [font_off]
    mov si, ax
    mov di, cx
    shl di, 6
    mov ax, cx
    shl ax, 8
    add di, ax
    add di, bx                      ; DI = y*320 + x
    mov ax, [font_seg]
    mov ds, ax
    mov bp, 8
.row:
    mov bl, [si]
    mov cx, 8
.col:
    shl bl, 1                       ; leftmost pixel = bit 7
    jnc .next
    mov [es:di], dl
.next:
    inc di
    loop .col
    add di, 312                     ; 320 - 8
    inc si
    dec bp
    jnz .row
    pop bp
    pop dx
    pop cx
    pop bx
    pop ax
    pop di
    pop si
    pop ds
    ret

; put_pixel : BX=x, CX=y, AL=colour (no clipping; caller clamps)
put_pixel:
    push ax
    mov di, cx
    shl di, 6
    mov ax, cx
    shl ax, 8
    add di, ax
    add di, bx
    pop ax
    mov [es:di], al
    ret

; draw_cursor : outlined arrow at (cursor_x, cursor_y)
;   '#' = black outline, 'W' = white fill, '.' = transparent
draw_cursor:
    mov si, cursor_bmp
    mov word [cur_r], 0
.row:
    cmp word [cur_r], CURSOR_H
    jge .done
    mov word [cur_c], 0
.col:
    cmp word [cur_c], CURSOR_W
    jge .next_row
    lodsb
    cmp al, '.'
    je .skip
    mov bx, [cursor_x]
    add bx, [cur_c]
    mov cx, [cursor_y]
    add cx, [cur_r]
    cmp al, '#'
    je .black
    mov al, C_WHITE
    jmp .plot
.black:
    mov al, C_BLACK
.plot:
    call put_pixel
.skip:
    inc word [cur_c]
    jmp .col
.next_row:
    inc word [cur_r]
    jmp .row
.done:
    ret

; set_palette : program DAC entries 0..23 from palette_data
set_palette:
    mov dx, 0x03C8
    xor al, al
    out dx, al
    inc dx                          ; 0x3C9 = DAC data
    mov si, palette_data
    mov cx, PAL_ENTRIES * 3
.loop:
    lodsb
    out dx, al
    loop .loop
    ret

; =============================================================
;  SCREENS
; =============================================================

draw_scene:
    ; desktop gradient: 8 bands of 24 rows (y 0..191)
    mov bx, 0
    mov cx, 0
    mov dx, 320
    mov si, 24
    mov al, C_TEAL
.bands:
    call fill
    add cx, 24
    inc al
    cmp cx, 192
    jb .bands

    TEXT 7, 6, C_DARK, str_logo     ; logo with drop shadow
    TEXT 6, 5, C_WHITE, str_logo

    ; taskbar with Start button (on every screen)
    RECT 0, 186, 320, 14, C_FACE
    RECT 0, 186, 320, 1, C_WHITE
    BEVEL 2, 188, 46, 10, C_WHITE, C_DARK
    RECT 3, 189, 44, 8, C_GREEN
    TEXT 5, 189, C_WHITE, str_start

    cmp byte [screen], SCR_SETUP
    jne .not_setup
    call draw_setup
    jmp .screen_done
.not_setup:
    cmp byte [screen], SCR_PROGRESS
    jne .not_progress
    call draw_progress
    jmp .screen_done
.not_progress:
    cmp byte [screen], SCR_CHOOSE
    jne .desktop
    call draw_choose
    jmp .screen_done
.desktop:
    call draw_desktop
.screen_done:
    call draw_cursor
    ret

draw_setup:
    RECT 32, 26, 264, 124, C_DARK               ; window shadow
    RECT 29, 23, 262, 122, C_FACE
    BEVEL 28, 22, 264, 124, C_WHITE, C_DARK
    RECT 31, 25, 258, 7, C_NAVY                 ; title bar gradient
    RECT 31, 32, 258, 7, C_BLUE
    TEXT 35, 28, C_WHITE, str_title

    TEXT 36, 46, C_BLACK, str_welcome1
    TEXT 36, 58, C_BLACK, str_welcome2
    TEXT 36, 70, C_BLACK, str_welcome3

    HIT BTN_X, BTN_Y, BTN_W, BTN_H              ; hover highlight
    mov ah, C_YELLOW
    or al, al
    jz .face
    mov ah, C_HOVER
.face:
    mov al, ah
    mov bx, BTN_X + 1
    mov cx, BTN_Y + 1
    mov dx, BTN_W - 2
    mov si, BTN_H - 2
    call fill
    BEVEL BTN_X, BTN_Y, BTN_W, BTN_H, C_WHITE, C_DARK
    TEXT BTN_X + 4, BTN_Y + 6, C_BLACK, str_install

    RECT 32, 109, 256, 16, C_WHITE              ; sunken hint panel
    BEVEL 31, 108, 258, 18, C_DARK, C_WHITE
    TEXT 36, 113, C_BLACK, str_hint
    ret

; dialog frame shared by the progress and choice screens
draw_dialog:
    RECT 44, 54, 240, 100, C_DARK
    RECT 40, 50, 240, 100, C_FACE
    BEVEL 40, 50, 240, 100, C_WHITE, C_DARK
    RECT 43, 53, 234, 12, C_NAVY
    TEXT 47, 55, C_WHITE, str_setup_title
    ret

draw_progress:
    call draw_dialog
    mov al, [pct]
    cmp al, 40
    jb .copy
    cmp al, 75
    jb .config
    TEXT 56, 74, C_BLACK, str_finish
    jmp .bar
.copy:
    TEXT 56, 74, C_BLACK, str_copy
    jmp .bar
.config:
    TEXT 56, 74, C_BLACK, str_config
.bar:
    BEVEL 56, 92, 208, 14, C_DARK, C_WHITE
    RECT 57, 93, 206, 12, C_WHITE
    mov bx, 57
    mov cx, 93
    mov dx, [bar_w]
    mov si, 12
    mov al, C_NAVY
    call fill
    ret

draw_choose:
    call draw_dialog
    TEXT 56, 72, C_BLACK, str_choose

    mov ah, C_FACE                  ; INSTALL button (yellow = selected)
    cmp byte [sel], 0
    jne .i_face
    mov ah, C_YELLOW
.i_face:
    mov al, ah
    mov bx, BTN_I_X + 1
    mov cx, BTN_CY + 1
    mov dx, BTN_CW - 2
    mov si, BTN_CH - 2
    call fill
    BEVEL BTN_I_X, BTN_CY, BTN_CW, BTN_CH, C_WHITE, C_DARK
    TEXT BTN_I_X + 12, BTN_CY + 6, C_BLACK, str_btn_install

    mov ah, C_FACE                  ; SKIP button
    cmp byte [sel], 1
    jne .s_face
    mov ah, C_YELLOW
.s_face:
    mov al, ah
    mov bx, BTN_S_X + 1
    mov cx, BTN_CY + 1
    mov dx, BTN_CW - 2
    mov si, BTN_CH - 2
    call fill
    BEVEL BTN_S_X, BTN_CY, BTN_CW, BTN_CH, C_WHITE, C_DARK
    TEXT BTN_S_X + 24, BTN_CY + 6, C_BLACK, str_btn_skip
    ret

draw_desktop:
    ; Notepad desktop icon and label
    RECT 28, 20, 28, 30, C_WHITE
    RECT 28, 20, 28, 6, C_NAVY
    BEVEL 28, 20, 28, 30, C_DARK, C_DARK
    RECT 32, 31, 20, 1, C_SHADOW
    RECT 32, 35, 20, 1, C_SHADOW
    RECT 32, 39, 20, 1, C_SHADOW
    RECT 32, 43, 14, 1, C_SHADOW
    TEXT 15, 57, C_DARK, str_notepad
    TEXT 14, 56, C_WHITE, str_notepad

    cmp byte [np_open], 0
    je .tray
    call draw_notepad
.tray:
    cmp byte [installed], 0
    je .live
    TEXT 238, 189, C_BLACK, str_tray_inst
    ret
.live:
    TEXT 276, 189, C_BLACK, str_tray_live
    ret


; =============================================================
;  DATA (lives in the loaded image)
; =============================================================
font_seg    dw 0
font_off    dw 0
text_color  db 0
screen      db SCR_SETUP
sel         db 0
installed   db 0
dirty       db 1
cursor_x    dw 0
cursor_y    dw 0
cur_r       dw 0
cur_c       dw 0
mouse_pkt   db 0, 0, 0
mouse_idx   dw 0
mouse_btn   db 0
mouse_click db 0
tick_start  dw 0
last_elapsed dw 0xFFFF
pct         db 0
bar_w       dw 0
np_open     db 0
np_len      dw 0
np_idx      dw 0
np_line     dw 0
np_col      dw 0
np_mode     db 0
np_last     dw 0
np_skip     dw 0
bv_x        dw 0
bv_y        dw 0
bv_w        dw 0
bv_h        dw 0
bv_hi       db 0
bv_lo       db 0

; RGB triplets, 6-bit per channel (0-63)
palette_data:
    db  0,  0,  0                   ;  0 black
    db 63, 63, 63                   ;  1 white
    db 46, 46, 46                   ;  2 window / taskbar face
    db 26, 26, 26                   ;  3 mid grey
    db 12, 12, 12                   ;  4 dark shadow
    db  4, 10, 34                   ;  5 navy title
    db 14, 28, 56                   ;  6 blue title
    db 20, 20, 20                   ;  7 spare
    db  6, 40, 12                   ;  8 start green
    db 16, 50, 20                   ;  9 spare
    db 63, 56,  8                   ; 10 button yellow
    db 20, 30, 20                   ; 11 spare
    db 48,  8,  8                   ; 12 red
    db  8, 48, 56                   ; 13 cyan
    db  0,  0,  0                   ; 14 spare
    db 40, 60, 63                   ; 15 hover cyan
    db  0, 14, 18                   ; 16 desktop gradient ...
    db  0, 17, 21                   ; 17
    db  0, 20, 24                   ; 18
    db  0, 23, 27                   ; 19
    db  0, 26, 30                   ; 20
    db  0, 29, 33                   ; 21
    db  0, 32, 36                   ; 22
    db  0, 35, 39                   ; 23

; 12x17 outlined arrow pointer
cursor_bmp:
    db "#..........."
    db "##.........."
    db "#W#........."
    db "#WW#........"
    db "#WWW#......."
    db "#WWWW#......"
    db "#WWWWW#....."
    db "#WWWWWW#...."
    db "#WWWWWWW#..."
    db "#WWWWWWWW#.."
    db "#WWWWW#....."
    db "#WW#WW#....."
    db "#W#.#WW#...."
    db "##..#WW#...."
    db "#....#WW#..."
    db ".....#WW#..."
    db "......##...."

%include "gui/text/installation1.asm"

; Pad the whole image to exactly IMAGE_BYTES (16 sectors)
times IMAGE_BYTES - ($ - $$) db 0
