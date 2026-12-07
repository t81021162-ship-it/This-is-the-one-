; =============================================================
;  gui/text/installation1.asm
;  GooberOS installer strings. Included by gui/gui_os.asm.
;  All strings are zero-terminated ASCII drawn with the BIOS
;  8x8 ROM font (int 10h, ax=1130h, bh=03h).
; =============================================================

str_logo      db "GOOBEROS", 0
str_title     db "GOOBEROS SETUP", 0
str_welcome1  db "Welcome to GooberOS Setup", 0
str_welcome2  db "Move with W A S D or arrows", 0
str_welcome3  db "Press Enter or Space to act", 0
str_install   db "INSTALL GOOBEROS", 0
str_hint      db "Aim at the button, then Enter", 0
str_status    db "NOT FINISHED { IMPLEMENT LATER}", 0
str_start     db "START", 0
