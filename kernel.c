/* kernel.c - SimpleOS: a tiny text-mode kernel. No graphics, just text.
 *
 * Flow:  splash (button) -> paywall -> terminal
 *   - Splash: press ENTER to "press the button". Each press pops up twice
 *             as many warning boxes as the last (2, 4, 8, ... max 512).
 *   - Press A on the splash screen to open the paywall.
 *   - Paywall: $29.99. Press ENTER on GET IT -> "NOT REALLY", then the terminal.
 */
#include <stdint.h>

#define COLS 80
#define ROWS 25
#define VGA_MEM ((volatile uint16_t *)0xB8000)

/* VGA colours (low nibble = foreground, high nibble = background) */
#define BLACK_ON_BLACK 0x00
#define RED            0x0C
#define GREEN          0x0A
#define YELLOW         0x0E
#define WHITE          0x0F
#define GREY           0x08
#define BUTTON         0x70   /* black on light grey */

/* Scancode set 1 make codes */
#define SC_ENTER 0x1C
#define SC_A     0x1E

static uint8_t attr = GREEN;   /* current terminal colour */
static int cx = 0, cy = 0;     /* terminal cursor */

void kmain(void);

/* ---------- port I/O ---------- */
static inline void outb(uint16_t port, uint8_t val) {
    __asm__ volatile ("outb %0, %1" : : "a"(val), "Nd"(port));
}
static inline uint8_t inb(uint16_t port) {
    uint8_t ret;
    __asm__ volatile ("inb %1, %0" : "=a"(ret) : "Nd"(port));
    return ret;
}

/* ---------- timing (approximate busy-wait) ---------- */
static void delay(uint32_t n) {
    for (volatile uint32_t i = 0; i < n; i++) { }
}

/* ---------- VGA text mode ---------- */
static void put_cell(int x, int y, char c, uint8_t a) {
    VGA_MEM[y * COLS + x] = (uint16_t)(uint8_t)c | ((uint16_t)a << 8);
}

static void clear_screen(uint8_t a) {
    for (int i = 0; i < COLS * ROWS; i++)
        VGA_MEM[i] = (uint16_t)(' ' | ((uint16_t)a << 8));
    cx = cy = 0;
}

static int str_len(const char *s) {
    int n = 0;
    while (s[n]) n++;
    return n;
}

static void put_str(int x, int y, const char *s, uint8_t a) {
    for (; *s && x < COLS && y < ROWS; s++, x++)
        put_cell(x, y, *s, a);
}

static void put_center(int y, const char *s, uint8_t a) {
    put_str((COLS - str_len(s)) / 2, y, s, a);
}

static void draw_box(int x, int y, int w, int h, uint8_t a) {
    for (int j = 0; j < h; j++) {
        for (int i = 0; i < w; i++) {
            char c = ' ';
            int top = (j == 0), bot = (j == h - 1);
            int left = (i == 0), right = (i == w - 1);
            if (top && left)       c = (char)0xC9;   /* double-line corners */
            else if (top && right) c = (char)0xBB;
            else if (bot && left)  c = (char)0xC8;
            else if (bot && right) c = (char)0xBC;
            else if (top || bot)   c = (char)0xCD;   /* horizontal */
            else if (left || right)c = (char)0xBA;   /* vertical */
            put_cell(x + i, y + j, c, a);
        }
    }
}

/* ---------- hardware cursor ---------- */
static void set_hw_cursor(int x, int y) {
    uint16_t pos = (uint16_t)(y * COLS + x);
    outb(0x3D4, 0x0F); outb(0x3D5, (uint8_t)(pos & 0xFF));
    outb(0x3D4, 0x0E); outb(0x3D5, (uint8_t)(pos >> 8));
}

static void cursor_show(int on) {
    outb(0x3D4, 0x0A);
    outb(0x3D5, on ? 0x0E : 0x20);   /* bit 5 set = cursor disabled */
}

/* ---------- keyboard (polled, scancode set 1) ---------- */
static const char sc_map[58] = {
    0,0,'1','2','3','4','5','6','7','8','9','0','-','=','\b','\t',
    'q','w','e','r','t','y','u','i','o','p','[',']','\n',0,
    'a','s','d','f','g','h','j','k','l',';','\'','`',0,'\\',
    'z','x','c','v','b','n','m',',','.','/',0,'*',0,' '
};

/* Returns the scancode of the next key press (ignores key releases). */
static uint8_t read_key(void) {
    for (;;) {
        while (!(inb(0x64) & 1)) { }
        uint8_t sc = inb(0x60);
        if (!(sc & 0x80)) return sc;
    }
}

static char key_to_char(uint8_t sc) {
    return sc < 58 ? sc_map[sc] : 0;
}

/* ---------- terminal output ---------- */
static void scroll_up(void) {
    for (int y = 1; y < ROWS; y++)
        for (int x = 0; x < COLS; x++)
            VGA_MEM[(y - 1) * COLS + x] = VGA_MEM[y * COLS + x];
    for (int x = 0; x < COLS; x++)
        put_cell(x, ROWS - 1, ' ', attr);
}

static void newline(void) {
    cx = 0;
    if (++cy >= ROWS) {
        scroll_up();
        cy = ROWS - 1;
    }
}

static void term_putc(char c) {
    if (c == '\n') { newline(); return; }
    put_cell(cx, cy, c, attr);
    if (++cx >= COLS) newline();
}

static void print(const char *s) {
    while (*s) term_putc(*s++);
}

static void println(const char *s) {
    print(s);
    newline();
}

/* Reads one line of input with echo and backspace. */
static void read_line(char *buf, int max) {
    int n = 0;
    for (;;) {
        char c = key_to_char(read_key());
        if (c == 0) continue;
        if (c == '\n') {
            newline();
            buf[n] = '\0';
            return;
        }
        if (c == '\b') {
            if (n > 0) {
                n--;
                if (cx > 0) cx--;
                put_cell(cx, cy, ' ', attr);
                set_hw_cursor(cx, cy);
            }
            continue;
        }
        if (n < max - 1 && c >= ' ' && c <= '~') {
            buf[n++] = c;
            term_putc(c);
            set_hw_cursor(cx, cy);
        }
    }
}

/* ---------- RTC (CMOS clock) ---------- */
static uint8_t cmos_read(uint8_t reg) {
    outb(0x70, reg);
    return inb(0x71);
}

static uint8_t bcd_to_bin(uint8_t v) {
    return (uint8_t)((v >> 4) * 10 + (v & 0x0F));
}

static void show_time(void) {
    while (cmos_read(0x0A) & 0x80) { }     /* wait for clock update to finish */
    uint8_t h = cmos_read(0x04);
    uint8_t m = cmos_read(0x02);
    uint8_t s = cmos_read(0x00);
    if (!(cmos_read(0x0B) & 0x04)) {       /* values are BCD unless bit 2 set */
        h = bcd_to_bin(h);
        m = bcd_to_bin(m);
        s = bcd_to_bin(s);
    }
    char buf[] = "Hardware clock: 00:00:00";
    buf[16] = (char)('0' + h / 10); buf[17] = (char)('0' + h % 10);
    buf[19] = (char)('0' + m / 10); buf[20] = (char)('0' + m % 10);
    buf[22] = (char)('0' + s / 10); buf[23] = (char)('0' + s % 10);
    println(buf);
}

/* ---------- commands ---------- */
static int is_cmd(const char *s, const char *cmd) {
    while (*cmd) {
        if (*s != *cmd) return 0;
        s++; cmd++;
    }
    return *s == '\0' || *s == ' ';
}

static void run_command(const char *s) {
    while (*s == ' ') s++;
    if (*s == '\0') return;

    if (is_cmd(s, "help"))
        println("Commands: help, about, echo <text>, whoami, time, clear, reboot, halt");
    else if (is_cmd(s, "about"))
        println("SimpleOS v0.1 - a tiny text-mode OS. No graphics, just text.");
    else if (is_cmd(s, "echo")) {
        const char *a = s + 4;
        while (*a == ' ') a++;
        println(a);
    }
    else if (is_cmd(s, "whoami"))
        println("guest");
    else if (is_cmd(s, "time"))
        show_time();
    else if (is_cmd(s, "clear"))
        clear_screen(attr);
    else if (is_cmd(s, "reboot")) {
        println("Rebooting...");
        delay(50000000);
        outb(0x64, 0xFE);                  /* keyboard controller reset line */
    }
    else if (is_cmd(s, "halt")) {
        println("System halted.");
        for (;;) __asm__ volatile ("cli; hlt");
    }
    else {
        print("unknown command: ");
        println(s);
    }
}

/* ---------- screens ---------- */

static void draw_box_popup_text(int x, int y, int w, uint8_t a) {
    put_str(x + (w - 7) / 2, y + 1, "WARNING", a);
    put_str(x + (w - 19) / 2, y + 3, "GET OFF THIS SCREEN", a);
}

static uint32_t rng_state = 0x12345678u;
static uint32_t rng(void) {
    rng_state = rng_state * 1103515245u + 12345u;
    return (rng_state >> 16) & 0x7FFF;
}

static void spawn_popup(void) {
    const int w = 30, h = 5;
    int x = (int)(rng() % (COLS - w));
    int y = (int)(rng() % (ROWS - h));
    uint8_t bg = (uint8_t)(1 + rng() % 6);          /* blue .. brown */
    uint8_t a = (uint8_t)((bg << 4) | WHITE);
    draw_box(x, y, w, h, a);
    draw_box_popup_text(x, y, w, a);
}

static void draw_splash(void) {
    clear_screen(GREEN);
    cursor_show(0);
    put_center(8,  "SIMPLE OS", WHITE);
    put_center(10, "Version 0.1", GREEN);
    put_center(13, "[ GET OFF THIS SCREEN ]", BUTTON);
    put_center(24, "Press ENTER to press the button", GREY);
}

/* Splash: ENTER presses the button (popups double each time, capped at 512).
 * A opens the paywall. */
static void splash(void) {
    int clicks = 0;
    draw_splash();
    for (;;) {
        uint8_t sc = read_key();
        if (sc == SC_ENTER) {
            if (clicks < 9) clicks++;      /* 2, 4, 8, ... 512 */
            int n = 1 << clicks;
            for (int i = 0; i < n; i++) spawn_popup();
        } else if (sc == SC_A) {
            return;
        }
    }
}

static void paywall(void) {
    clear_screen(GREEN);
    cursor_show(0);
    put_center(6,  "UNLOCK THE REAL OS", WHITE);
    put_center(9,  "Full access to the real terminal.", GREEN);
    put_center(12, "$29.99 to get", YELLOW);
    put_center(15, "[ GET IT ]", BUTTON);
    put_center(24, "Press ENTER to press the button", GREY);

    while (read_key() != SC_ENTER) { }

    clear_screen(RED);
    put_center(11, "NOT REALLY.", RED);
    put_center(12, "It just won't charge you.", RED);
    delay(200000000);
}

static void terminal(void) {
    attr = GREEN;
    clear_screen(attr);
    cursor_show(1);
    println("SimpleOS terminal. Type 'help' for a list of commands.");

    char line[128];
    for (;;) {
        print("guest@simpleos:~$ ");
        set_hw_cursor(cx, cy);
        read_line(line, sizeof line);
        run_command(line);
    }
}

void kmain(void) {
    splash();
    paywall();
    terminal();
}
