/* mouse.c - PS/2 mouse driver (polled, no interrupts).
 *
 * Moves a pointer over the text screen (drawn as an inverted cell) and
 * reports left-button clicks through mouse_click / mx / my.
 */
#include "os.h"

int mx = 40, my = 12;        /* pointer position, in text cells */
int mouse_click = 0;         /* set when the left button goes down */

static int ptr_on = 0;       /* pointer is enabled on the current screen */
static int ptr_drawn = 0;    /* pointer is currently drawn */
static int ptr_x, ptr_y;
static uint16_t ptr_saved;   /* cell content under the pointer */

static uint8_t pkt[3];       /* 3-byte mouse packet being assembled */
static int pidx = 0;
static int prev_left = 0;
static int acc_x = 0, acc_y = 0;   /* sub-cell movement accumulators */

/* ---------- drawing ---------- */
static void pointer_clear(void) {
    if (ptr_drawn) {
        VGA_MEM[ptr_y * COLS + ptr_x] = ptr_saved;
        ptr_drawn = 0;
    }
}

static void pointer_draw(void) {
    if (!ptr_on || ptr_drawn) return;
    volatile uint16_t *cell = &VGA_MEM[my * COLS + mx];
    ptr_x = mx;
    ptr_y = my;
    ptr_saved = *cell;
    uint8_t ch = (uint8_t)(ptr_saved & 0xFF);
    uint8_t a  = (uint8_t)(ptr_saved >> 8);
    uint8_t inv = (uint8_t)(((a & 0x0F) << 4) | ((a >> 4) & 0x0F));
    if (ch == 0) ch = ' ';
    *cell = (uint16_t)(ch | (inv << 8));
    ptr_drawn = 1;
}

/* The screen was redrawn underneath the pointer: forget the saved cell. */
void pointer_forget(void) {
    ptr_drawn = 0;
}

void pointer_on(int on) {
    pointer_clear();
    ptr_on = on;
    pointer_draw();
}

/* Call after drawing over the pointer (e.g. a new popup). */
void pointer_refresh(void) {
    pointer_forget();
    pointer_draw();
}

int in_rect(int x, int y, int rx, int ry, int rw, int rh) {
    return x >= rx && x < rx + rw && y >= ry && y < ry + rh;
}

/* ---------- movement ---------- */
static void move_by(int dx, int dy) {
    acc_x += dx;
    acc_y += dy;
    int sx = acc_x / 4;      /* about 4 mouse units per column */
    int sy = acc_y / 8;      /* about 8 mouse units per row */
    acc_x -= sx * 4;
    acc_y -= sy * 8;
    if (sx == 0 && sy == 0) return;

    int nx = mx + sx, ny = my + sy;
    if (nx < 0) nx = 0;
    if (nx >= COLS) nx = COLS - 1;
    if (ny < 0) ny = 0;
    if (ny >= ROWS) ny = ROWS - 1;

    pointer_clear();
    mx = nx;
    my = ny;
    pointer_draw();
}

/* ---------- PS/2 controller plumbing ---------- */
static int ps2_wait_write(void) {
    for (int i = 0; i < 100000; i++)
        if (!(inb(0x64) & 0x02)) return 1;   /* input buffer empty */
    return 0;
}

static int ps2_wait_read(void) {
    for (int i = 0; i < 100000; i++)
        if (inb(0x64) & 0x01) return 1;      /* output buffer full */
    return 0;
}

/* Sends a command to the mouse and checks for the 0xFA acknowledgement. */
static int mouse_cmd(uint8_t cmd) {
    if (!ps2_wait_write()) return 0;
    outb(0x64, 0xD4);                        /* next byte goes to the mouse */
    if (!ps2_wait_write()) return 0;
    outb(0x60, cmd);
    if (!ps2_wait_read()) return 0;
    return inb(0x60) == 0xFA;
}

int mouse_init(void) {
    if (!ps2_wait_write()) return 0;
    outb(0x64, 0xA8);                        /* enable the auxiliary (mouse) port */

    if (!ps2_wait_write()) return 0;
    outb(0x64, 0x20);                        /* read controller config byte */
    if (!ps2_wait_read()) return 0;
    uint8_t cfg = inb(0x60);
    cfg &= (uint8_t)~0x20;                   /* enable the mouse clock */

    if (!ps2_wait_write()) return 0;
    outb(0x64, 0x60);                        /* write controller config byte */
    if (!ps2_wait_write()) return 0;
    outb(0x60, cfg);

    if (!mouse_cmd(0xF6)) return 0;          /* set defaults */
    if (!mouse_cmd(0xF4)) return 0;          /* enable data reporting */
    return 1;
}

/* Called by the keyboard poller for every byte that comes from the mouse. */
void mouse_byte(uint8_t b) {
    if (pidx == 0 && !(b & 0x08)) return;    /* out of sync: bit 3 is always set */
    pkt[pidx++] = b;
    if (pidx < 3) return;
    pidx = 0;

    uint8_t flags = pkt[0];
    int dx = pkt[1] - ((flags & 0x10) ? 256 : 0);
    int dy = pkt[2] - ((flags & 0x20) ? 256 : 0);

    int left = flags & 0x01;
    if (left && !prev_left) mouse_click = 1;   /* button went down */
    prev_left = left;

    move_by(dx, -dy);                        /* screen rows grow downwards */
}
