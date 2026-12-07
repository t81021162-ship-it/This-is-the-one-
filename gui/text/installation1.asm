; =============================================================
;  gui/text/installation1.asm
;  GooberOS installer and desktop strings. Included by gui/gui_os.asm.
;  All strings are zero-terminated ASCII drawn with the BIOS
;  8x8 ROM font (int 10h, ax=1130h, bh=03h).
; =============================================================

str_logo          db "GOOBEROS", 0
str_title         db "GOOBEROS SETUP", 0
str_setup_title   db "GooberOS Setup", 0
str_welcome1      db "Welcome to GooberOS Setup", 0
str_welcome2      db "Move with mouse, WASD or arrows", 0
str_welcome3      db "Press Enter or Space to act", 0
str_install       db "INSTALL GOOBEROS", 0
str_hint          db "Click the button or press Enter", 0
str_start         db "START", 0
str_copy          db "Copying files...", 0
str_config        db "Configuring GooberOS...", 0
str_finish        db "Finishing up...", 0
str_choose        db "Install GooberOS now?", 0
str_btn_install   db "INSTALL", 0
str_btn_skip      db "SKIP", 0
str_np_title      db "Untitled - Notepad", 0
str_x             db "X", 0
str_notepad       db "NOTEPAD", 0
str_tray_inst     db "INSTALLED", 0
str_tray_live     db "LIVE", 0
