/* kernel.c - SimpleOS: a tiny text-mode kernel.
 *
 * Flow:  splash (button) -> paywall -> terminal
 *   splash:   click the button or press ENTER. Each press pops up twice as
 *             many warning boxes as the last (2, 4, 8, ... max 512).
 *             Press A to open the paywall.
 *   paywall:  $29.99. Click GET IT or press ENTER -> "NOT REALLY" -> terminal.
 *   terminal: type commands (try "help" or "tinypy").
 */
#include "os.h"

static uint8_t attr = GREEN;   /* current terminal colour */
static int cx = 0, cy = 0;     /* terminal cursor */

/* ---------- timing ---------- */
void delay(uint32_t n) {
    for (volatile uint32_t i = 0; i < n; i++) { }
}

/* ---------- VGA text mode ---------- */
void put_cell(int x, int y, char c, uint8_t a) {
    VGA_MEM[y * COLS + x] = (uint16_t)(uint8_t)c | ((uint16_t)a << 8);
}

void clear_screen(uint8_t a) {
    for (int i = 0; i < COLS * ROWS; i++)
        VGA_MEM[i] = (uint16_t)(' ' | ((uint16_t)a << 8));
    cx = cy = 0;
    pointer_forget();
}

int str_len(const char *s) {
    int n = 0;
    while (s[n]) n++;
    return n;
}

void put_str(int x, int y, const char *s, uint8_t a) {
    for (; *s && x < COLS && y < ROWS; s++, x++)
        put_cell(x, y, *s, a);
}

void put_center(int y, const char *s, uint8_t a) {
    put_str((COLS - str_len(s)) / 2, y, s, a);
}

void draw_box(int x, int y, int w, int h, uint8_t a) {
    for (int j = 0; j < h; j++) {
        for (int i = 0; i < w; i++) {
            char c = ' ';
            int top = (j == 0), bot = (j == h - 1);
            int left = (i == 0), right = (i == w - 1);
            if (top && left)        c = (char)0xC9;   /* double-line corners */
            else if (top && right)  c = (char)0xBB;
            else if (bot && left)   c = (char)0xC8;
            else if (bot && right)  c = (char)0xBC;
            else if (top || bot)    c = (char)0xCD;   /* horizontal */
            else if (left || right) c = (char)0xBA;   /* vertical */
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

/* ---------- keyboard (scancode set 1, polled) ---------- */
#define KQ_SIZE 32
#define SC_COUNT 58

static const char sc_map[SC_COUNT] = {
    0,0,'1','2','3','4','5','6','7','8','9','0','-','=','\b','\t',
    'q','w','e','r','t','y','u','i','o','p','[',']','\n',0,
    'a','s','d','f','g','h','j','k','l',';','\'','`',0,'\\',
    'z','x','c','v','b','n','m',',','.','/',0,'*',0,' '
};

static const char sc_shift[SC_COUNT] = {
    0,0,'!','@','#','$','%','^','&','*','(',')','_','+','\b','\t',
    'Q','W','E','R','T','Y','U','I','O','P','{','}','\n',0,
    'A','S','D','F','G','H','J','K','L',':','"','~',0,'|',
    'Z','X','C','V','B','N','M','<','>','?',0,'*',0,' '
};

static Key kq[KQ_SIZE];
static int kq_head = 0, kq_tail = 0;
static int shift_down = 0;

int key_ready(void) {
    return kq_head != kq_tail;
}

Key pop_key(void) {
    Key k = kq[kq_head];
    kq_head = (kq_head + 1) % KQ_SIZE;
    return k;
}

void poll_input(void) {
    uint8_t st = inb(0x64);
    if (!(st & 0x01)) return;                    /* nothing waiting */
    uint8_t data = inb(0x60);
    if (st & 0x20) { mouse_byte(data); return; } /* byte came from the mouse */

    uint8_t code = data & 0x7F;
    int released = data & 0x80;
    if (code == 0x2A || code == 0x36) {          /* left / right Shift */
        shift_down = !released;
        return;
    }
    if (released || code >= SC_COUNT) return;   /* ignore releases and unused keys */

    int next = (kq_tail + 1) % KQ_SIZE;
    if (next == kq_head) return;                 /* queue full: drop the key */
    kq[kq_tail].sc = code;
    kq[kq_tail].ch = shift_down ? sc_shift[code] : sc_map[code];
    kq_tail = next;
}

Key read_key(void) {
    for (;;) {
        poll_input();
        if (key_ready()) return pop_key();
    }
}

/* ---------- terminal output ---------- */
static void scroll_up(void) {
    for (int y = 1; y < ROWS; y++)
        for (int x = 0; x < COLS; x++)
            VGA_MEM[(y - 1) * COLS + x] = VGA_MEM[y * COLS + x];
    for (int x = 0; x < COLS; x++)
        put_cell(x, ROWS - 1, ' ', attr);
}

void newline(void) {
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

void print(const char *s) {
    while (*s) term_putc(*s++);
}

void println(const char *s) {
    print(s);
    newline();
}

/* Reads one line of input with echo and backspace. */
void read_line(char *buf, int max) {
    int n = 0;
    set_hw_cursor(cx, cy);
    for (;;) {
        char c = read_key().ch;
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
        println("Commands: help, about, echo <text>, whoami, time, tinypy, clear, reboot, halt");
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
    else if (is_cmd(s, "tinypy")) {
        const char *code = s + 6;
        while (*code == ' ') code++;
        if (*code) tinypy_run_line(code);   /* one line: tinypy print(2 * 21) */
        else tinypy_repl();                 /* interactive: tinypy */
    }
    else if (is_cmd(s, "clear"))
        clear_screen(attr);
    else if (is_cmd(s, "reboot")) {
        println("Rebooting...");
        delay(50000000);
        outb(0x64, 0xFE);                   /* keyboard controller reset line */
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

#define SPLASH_BTN_X 28      /* "[ GET OFF THIS SCREEN ]" centred on row 13 */
#define SPLASH_BTN_Y 13
#define SPLASH_BTN_W 23
#define PAY_BTN_X    35      /* "[ GET IT ]" centred on row 15 */
#define PAY_BTN_Y    15
#define PAY_BTN_W    10

static void draw_popup_text(int x, int y, int w, uint8_t a) {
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
    draw_popup_text(x, y, w, a);
}

static void draw_splash(void) {
    clear_screen(GREEN);
    cursor_show(0);
    put_center(8,  "SIMPLE OS", WHITE);
    put_center(10, "Version 0.1", GREEN);
    put_center(SPLASH_BTN_Y, "[ GET OFF THIS SCREEN ]", BUTTON);
    put_center(24, "Click the button or press ENTER", GREY);
}

static void splash(void) {
    int clicks = 0;
    draw_splash();
    mouse_click = 0;
    pointer_on(1);
    for (;;) {
        poll_input();
        int press = 0;
        if (key_ready()) {
            Key k = pop_key();
            if (k.sc == SC_A) return;            /* A: secret door to the paywall */
            if (k.sc == SC_ENTER) press = 1;
        }
        if (mouse_click) {
            mouse_click = 0;
            if (in_rect(mx, my, SPLASH_BTN_X, SPLASH_BTN_Y, SPLASH_BTN_W, 1))
                press = 1;
        }
        if (press) {
            if (clicks < 9) clicks++;            /* 2, 4, 8, ... 512 */
            int n = 1 << clicks;
            for (int i = 0; i < n; i++) spawn_popup();
            pointer_refresh();
        }
    }
}

static void paywall(void) {
    clear_screen(GREEN);
    cursor_show(0);
    put_center(6,  "UNLOCK THE REAL OS", WHITE);
    put_center(9,  "Full access to the real terminal.", GREEN);
    put_center(12, "$29.99 to get", YELLOW);
    put_center(PAY_BTN_Y, "[ GET IT ]", BUTTON);
    put_center(24, "Click the button or press ENTER", GREY);

    mouse_click = 0;
    pointer_on(1);
    for (;;) {
        poll_input();
        if (key_ready() && pop_key().sc == SC_ENTER) break;
        if (mouse_click) {
            mouse_click = 0;
            if (in_rect(mx, my, PAY_BTN_X, PAY_BTN_Y, PAY_BTN_W, 1)) break;
        }
    }
    pointer_on(0);

    clear_screen(RED);
    put_center(11, "NOT REALLY.", RED);
    put_center(12, "It just won't charge you.", RED);
    delay(200000000);
}

static void terminal(void) {
    pointer_on(0);
    mouse_click = 0;
    attr = GREEN;
    clear_screen(attr);
    cursor_show(1);
    println("SimpleOS terminal. Type 'help' for a list of commands.");

    char line[128];
    for (;;) {
        print("guest@simpleos:~$ ");
        read_line(line, sizeof line);
        run_command(line);
    }
}

void kmain(void) {
    (void)mouse_init();      /* optional: the keyboard works without a mouse */
    splash();
    paywall();
    terminal();
}
