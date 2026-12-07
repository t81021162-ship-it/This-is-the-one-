; =============================================================
;  GooberOS - 16-bit real-mode graphical desktop (NASM, flat binary)
;  gui/gui_os.asm
;
;  Build : nasm -f bin -I. gui/gui_os.asm -o gui/gui_os.bin
;  Image : 2048 bytes = 4 sectors. Sector 1 is the boot sector
;          (0xAA55 at offset 510). Sectors 2-4 are read by BIOS
;          int 13h (ah=02h) into 0x0000:0x7E00.
; =============================================================

[BITS 16]
[ORG 0x7C00]

%define IMAGE_BYTES     2048        ; total binary size (4 sectors)
%define EXTRA_SECTORS   3           ; sectors 2..4, loaded at 0x7E00
%define PAL_ENTRIES     24

%define CURSOR_W        12
%define CURSOR_H        17
%define CURSOR_MAX_X   (320 - CURSOR_W)
%define CURSOR_MAX_Y   (200 - CURSOR_H)
%define CURSOR_STEP     4

%define BTN_X           92
%define BTN_Y           84
%define BTN_W           136
%define BTN_H           20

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

; ---- helper macros -------------------------------------------
%macro RECT 5                       ; x, y, w, h, color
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

%macro TEXT 4                       ; x, y, color, string label
    mov bx, %1
    mov cx, %2
    mov al, %3
    mov si, %4
    call draw_str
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
;  STAGE 2 : loaded to 0x0000:0x7E00 (sectors 2..4)
; =============================================================
stage2:
    mov ax, 0x0013                  ; VGA mode 13h: 320x200, 256 colours
    int 0x10

    mov ax, 0x1130                  ; get BIOS 8x8 ROM font pointer
    mov bh, 0x03                    ;   (chars 0-255, 8 bytes each)
    int 0x10
    mov [font_seg], es
    mov [font_off], bp

    mov ax, 0xA000                  ; draw straight into VGA memory
    mov es, ax

    call set_palette
    mov word [cursor_x], 150
    mov word [cursor_y], 96
    sti

main_loop:
    call draw_scene

.wait_key:                          ; poll keyboard without blocking
    mov ah, 0x01                    ; int 16h ah=01h: key waiting? (ZF=0)
    int 0x16
    jnz .have_key
    hlt                             ; sleep until next timer tick
    jmp .wait_key
.have_key:
    xor ah, ah                      ; int 16h ah=00h: read key
    int 0x16                        ; AL=ASCII (0 for arrows), AH=scan
    call handle_key
    jmp main_loop

; ---- input ----------------------------------------------------
; AL = ASCII, AH = scan code
handle_key:
    cmp al, 0
    jne .ascii
    cmp ah, 0x48                    ; up arrow
    je .up
    cmp ah, 0x50                    ; down arrow
    je .down
    cmp ah, 0x4B                    ; left arrow
    je .left
    cmp ah, 0x4D                    ; right arrow
    je .right
    ret
.ascii:
    cmp al, 0x0D                    ; Enter
    je click
    cmp al, 0x20                    ; Space
    je click
    or al, 0x20                     ; fold upper case to lower case
    cmp al, 'w'
    je .up
    cmp al, 's'
    je .down
    cmp al, 'a'
    je .left
    cmp al, 'd'
    je .right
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
    mov bx, -CURSOR_STEP
    mov cx, 0
    jmp move_cursor
.right:
    mov bx, CURSOR_STEP
    mov cx, 0
    jmp move_cursor

; BX = dx, CX = dy (signed). Clamps the pointer to the screen.
move_cursor:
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

; Enter/Space: if the pointer tip is on the button, show the status.
click:
    call over_button
    test al, al
    jz .miss
    mov byte [status_on], 1
.miss:
    ret

; Returns AL = 1 when the pointer tip is inside the button, else 0.
over_button:
    mov ax, [cursor_x]
    cmp ax, BTN_X
    jl .no
    cmp ax, BTN_X + BTN_W
    jge .no
    mov ax, [cursor_y]
    cmp ax, BTN_Y
    jl .no
    cmp ax, BTN_Y + BTN_H
    jge .no
    mov al, 1
    ret
.no:
    xor al, al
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
;         Draws a 1-pixel raised (or sunken, by swapping colours) frame.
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
;   Reads the 8x8 glyph from the BIOS ROM font (DS temporarily = font
;   segment) and plots set bits to VGA memory at ES:DI. Clear bits are
;   transparent. Preserves all registers.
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
    mov si, ax                      ; SI = glyph offset
    mov di, cx
    shl di, 6
    mov ax, cx
    shl ax, 8
    add di, ax
    add di, bx                      ; DI = y*320 + x
    mov ax, [font_seg]
    mov ds, ax                      ; DS:SI -> glyph rows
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

; draw_cursor : outlined arrow pointer at (cursor_x, cursor_y)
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

; -------------------------------------------------------------
;  draw_scene : full frame, then the pointer on top
; -------------------------------------------------------------
draw_scene:
    ; desktop: 8 teal bands of 24 rows (y 0..191)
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

    ; logo with drop shadow (top-left)
    TEXT 7, 6, C_DARK, str_logo
    TEXT 6, 5, C_WHITE, str_logo

    ; window drop shadow, body, bevel
    RECT 32, 26, 264, 124, C_DARK
    RECT 29, 23, 262, 122, C_FACE
    BEVEL 28, 22, 264, 124, C_WHITE, C_DARK

    ; title bar: two-tone navy/blue gradient
    RECT 31, 25, 258, 7, C_NAVY
    RECT 31, 32, 258, 7, C_BLUE
    TEXT 35, 28, C_WHITE, str_title

    ; welcome text
    TEXT 36, 46, C_BLACK, str_welcome1
    TEXT 36, 58, C_BLACK, str_welcome2
    TEXT 36, 70, C_BLACK, str_welcome3

    ; INSTALL GOOBEROS button (turns cyan while the pointer is over it)
    call over_button
    mov ah, C_YELLOW
    or al, al
    jz .btn_face
    mov ah, C_HOVER
.btn_face:
    mov al, ah
    mov bx, BTN_X + 1
    mov cx, BTN_Y + 1
    mov dx, BTN_W - 2
    mov si, BTN_H - 2
    call fill
    BEVEL BTN_X, BTN_Y, BTN_W, BTN_H, C_WHITE, C_DARK
    TEXT BTN_X + 4, BTN_Y + 6, C_BLACK, str_install

    ; status panel (sunken white well) with the message or a hint
    RECT 32, 109, 256, 16, C_WHITE
    BEVEL 31, 108, 258, 18, C_DARK, C_WHITE
    cmp byte [status_on], 0
    je .hint
    TEXT 36, 113, C_NAVY, str_status
    jmp .after_status
.hint:
    TEXT 44, 113, C_BLACK, str_hint
.after_status:

    ; taskbar with styled Start button
    RECT 0, 186, 320, 14, C_FACE
    RECT 0, 186, 320, 1, C_WHITE
    BEVEL 2, 188, 46, 10, C_WHITE, C_DARK
    RECT 3, 189, 44, 8, C_GREEN
    TEXT 5, 189, C_WHITE, str_start

    call draw_cursor
    ret

; =============================================================
;  DATA (lives in the loaded image)
; =============================================================
font_seg    dw 0
font_off    dw 0
text_color  db 0
status_on   db 0
cursor_x    dw 0
cursor_y    dw 0
cur_r       dw 0
cur_c       dw 0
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

; Pad the whole image to exactly IMAGE_BYTES (4 sectors)
times IMAGE_BYTES - ($ - $$) db 0
