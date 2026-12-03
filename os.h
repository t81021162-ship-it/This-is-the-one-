/* os.h - shared declarations for SimpleOS. */
#ifndef OS_H
#define OS_H

#include <stdint.h>

#define COLS 80
#define ROWS 25
#define VGA_MEM ((volatile uint16_t *)0xB8000)

/* VGA colours: low nibble = foreground, high nibble = background */
#define RED     0x0C
#define GREEN   0x0A
#define YELLOW  0x0E
#define WHITE   0x0F
#define GREY    0x08
#define BUTTON  0x70   /* black on light grey */

/* Scancode set 1 make codes */
#define SC_ENTER 0x1C
#define SC_A     0x1E

/* A translated key press */
typedef struct {
    uint8_t sc;        /* raw scancode */
    char    ch;        /* character (0 if none), Shift applied */
} Key;

static inline void outb(uint16_t port, uint8_t val) {
    __asm__ volatile ("outb %0, %1" : : "a"(val), "Nd"(port));
}

static inline uint8_t inb(uint16_t port) {
    uint8_t ret;
    __asm__ volatile ("inb %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}

/* timing (approximate busy-wait) */
void delay(uint32_t n);

/* screen */
void put_cell(int x, int y, char c, uint8_t a);
void clear_screen(uint8_t a);
int  str_len(const char *s);
void put_str(int x, int y, const char *s, uint8_t a);
void put_center(int y, const char *s, uint8_t a);
void draw_box(int x, int y, int w, int h, uint8_t a);

/* terminal text */
void newline(void);
void print(const char *s);
void println(const char *s);
void read_line(char *buf, int max);

/* keyboard */
void poll_input(void);     /* handle at most one byte from the PS/2 controller */
int  key_ready(void);
Key  pop_key(void);        /* only call when key_ready() */
Key  read_key(void);       /* blocks until a key is pressed */

/* mouse */
extern int mouse_click;    /* set when the left button goes down */
extern int mx, my;        /* pointer position in text cells */
int  mouse_init(void);
void mouse_byte(uint8_t b);
void pointer_on(int on);
void pointer_refresh(void);
void pointer_forget(void);
int  in_rect(int x, int y, int rx, int ry, int rw, int rh);

/* tinypy language */
void tinypy_run_line(const char *line);
void tinypy_repl(void);

#endif
