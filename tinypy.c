/* tinypy.c - a tiny Python-like language for SimpleOS.
 *
 * Supported:
 *   integers, "strings" and 'strings', variables:  name = value
 *   + - * / %  (unary -), == != < > <= >=, parentheses
 *   print(a, b, ...)        and bare expressions (their value is printed)
 *   # comments
 *
 * Use it from the terminal:
 *   tinypy                  interactive prompt (type exit to leave)
 *   tinypy print(2 * 21)    run one line
 *
 * Not yet: if / while / def blocks, lists, input().
 */
#include "os.h"

#define MAX_TOK  64
#define MAX_STR  128
#define NAME_MAX 16
#define MAX_VARS 32

enum { T_NUM, T_STR, T_ID, T_OP, T_LP, T_RP, T_COMMA, T_END };

typedef struct { int kind; int num; char text[MAX_STR]; } Token;
typedef struct { int is_str; int num; char str[MAX_STR]; } Value;
typedef struct { int used; char name[NAME_MAX]; Value v; } Var;

static Token toks[MAX_TOK];
static int pos;
static int err;
static char errmsg[80];
static Var vars[MAX_VARS];

/* ---------- small helpers ---------- */
static int str_eq(const char *a, const char *b) {
    while (*a && *a == *b) { a++; b++; }
    return *a == *b;
}

static int str_cmp(const char *a, const char *b) {
    while (*a && *a == *b) { a++; b++; }
    return (unsigned char)*a - (unsigned char)*b;
}

static void str_copy(char *dst, const char *src, int max) {
    int n = 0;
    while (src[n] && n < max - 1) { dst[n] = src[n]; n++; }
    dst[n] = '\0';
}

static void int_to_str(int v, char *out) {
    char tmp[12];
    int n = 0, k = 0;
    unsigned int u = (v < 0) ? 0u - (unsigned int)v : (unsigned int)v;
    do { tmp[n++] = (char)('0' + u % 10); u /= 10; } while (u);
    if (v < 0) out[k++] = '-';
    while (n) out[k++] = tmp[--n];
    out[k] = '\0';
}

/* Records an error (only the first one counts). */
static void fail(const char *a, const char *b, const char *c) {
    if (err) return;
    err = 1;
    int n = 0;
    for (const char *s = a; *s && n < 79; s++) errmsg[n++] = *s;
    for (const char *s = b; *s && n < 79; s++) errmsg[n++] = *s;
    for (const char *s = c; *s && n < 79; s++) errmsg[n++] = *s;
    errmsg[n] = '\0';
}

/* ---------- values and variables ---------- */
static Value make_int(int n) {
    Value v;
    v.is_str = 0; v.num = n; v.str[0] = '\0';
    return v;
}

static Value make_str(const char *s) {
    Value v;
    v.is_str = 1; v.num = 0;
    str_copy(v.str, s, MAX_STR);
    return v;
}

static void to_text(const Value *v, char *out) {
    if (v->is_str) str_copy(out, v->str, MAX_STR);
    else int_to_str(v->num, out);
}

static Var *find_var(const char *name) {
    for (int i = 0; i < MAX_VARS; i++)
        if (vars[i].used && str_eq(vars[i].name, name)) return &vars[i];
    return 0;
}

/* ---------- tokenizer ---------- */
static int is_digit(char c) { return c >= '0' && c <= '9'; }
static int is_alpha(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

static void tokenize(const char *s) {
    int n = 0;
    pos = 0;
    while (*s) {
        char c = *s;
        if (c == ' ' || c == '\t') { s++; continue; }
        if (c == '#') break;
        if (n >= MAX_TOK - 1) { fail("SyntaxError: ", "line too long", ""); return; }

        Token *t = &toks[n];
        t->kind = T_END;
        t->num = 0;
        t->text[0] = '\0';

        if (is_digit(c)) {
            int v = 0;
            while (is_digit(*s)) { v = v * 10 + (*s - '0'); s++; }
            t->kind = T_NUM;
            t->num = v;
        } else if (is_alpha(c)) {
            int k = 0;
            while (is_alpha(*s) || is_digit(*s)) {
                if (k < NAME_MAX - 1) t->text[k++] = *s;
                s++;
            }
            t->text[k] = '\0';
            t->kind = T_ID;
        } else if (c == '"' || c == '\'') {
            int k = 0;
            s++;
            while (*s && *s != c) {
                if (k < MAX_STR - 1) t->text[k++] = *s;
                s++;
            }
            if (*s != c) { fail("SyntaxError: ", "unterminated string", ""); return; }
            s++;
            t->text[k] = '\0';
            t->kind = T_STR;
        } else if (c == '(') { t->kind = T_LP; s++; }
        else if (c == ')') { t->kind = T_RP; s++; }
        else if (c == ',') { t->kind = T_COMMA; s++; }
        else if (c == '=' || c == '!' || c == '<' || c == '>') {
            int k = 0;
            t->text[k++] = c;
            s++;
            if (*s == '=') { t->text[k++] = '='; s++; }
            t->text[k] = '\0';
            if (c == '!' && k == 1) { fail("SyntaxError: ", "invalid syntax", ""); return; }
            t->kind = T_OP;
        } else if (c == '+' || c == '-' || c == '*' || c == '/' || c == '%') {
            t->text[0] = c;
            t->text[1] = '\0';
            t->kind = T_OP;
            s++;
        } else {
            fail("SyntaxError: ", "invalid character", "");
            return;
        }
        n++;
    }
    toks[n].kind = T_END;
    toks[n].num = 0;
    toks[n].text[0] = '\0';
}

/* ---------- parser / evaluator (recursive descent) ----------
 * Once an error is set, every parse function returns at once,
 * so the first error wins and nothing else runs.
 */
static Value parse_expr(void);

static Value parse_atom(void) {
    Value v = make_int(0);
    if (err) return v;
    Token *t = &toks[pos];

    if (t->kind == T_NUM) { pos++; return make_int(t->num); }
    if (t->kind == T_STR) { pos++; return make_str(t->text); }

    if (t->kind == T_ID) {
        Var *var = find_var(t->text);
        pos++;
        if (!var) {
            fail("NameError: name '", t->text, "' is not defined");
            return v;
        }
        return var->v;
    }

    if (t->kind == T_LP) {
        pos++;
        v = parse_expr();
        if (err) return v;
        if (toks[pos].kind != T_RP) { fail("SyntaxError: ", "expected ')'", ""); return v; }
        pos++;
        return v;
    }

    if (t->kind == T_OP && str_eq(t->text, "-")) {
        pos++;
        v = parse_atom();
        if (err) return v;
        if (v.is_str) { fail("TypeError: ", "bad operand type for unary -", ""); return v; }
        v.num = -v.num;
        return v;
    }

    fail("SyntaxError: ", "invalid syntax", "");
    return v;
}

static Value parse_term(void) {
    Value l = parse_atom();
    while (!err && toks[pos].kind == T_OP &&
           (str_eq(toks[pos].text, "*") || str_eq(toks[pos].text, "/") ||
            str_eq(toks[pos].text, "%"))) {
        char op = toks[pos].text[0];
        pos++;
        Value r = parse_atom();
        if (err) return l;
        if (l.is_str || r.is_str) { fail("TypeError: ", "unsupported operand type", ""); return l; }
        if (op == '*') {
            l.num = l.num * r.num;
        } else if (r.num == 0) {
            fail("ZeroDivisionError: ", "division by zero", "");
            return l;
        } else if (op == '/') {
            l.num = l.num / r.num;
        } else {
            l.num = l.num % r.num;
        }
    }
    return l;
}

static Value parse_sum(void) {
    Value l = parse_term();
    while (!err && toks[pos].kind == T_OP &&
           (str_eq(toks[pos].text, "+") || str_eq(toks[pos].text, "-"))) {
        char op = toks[pos].text[0];
        pos++;
        Value r = parse_term();
        if (err) return l;
        if (l.is_str && r.is_str && op == '+') {
            char joined[MAX_STR];
            int k = 0;
            for (int i = 0; l.str[i] && k < MAX_STR - 1; i++) joined[k++] = l.str[i];
            for (int i = 0; r.str[i] && k < MAX_STR - 1; i++) joined[k++] = r.str[i];
            joined[k] = '\0';
            l = make_str(joined);
        } else if (l.is_str || r.is_str) {
            fail("TypeError: ", "unsupported operand type", "");
            return l;
        } else if (op == '+') {
            l.num = l.num + r.num;
        } else {
            l.num = l.num - r.num;
        }
    }
    return l;
}

static int is_cmp_op(const char *s) {
    return str_eq(s, "==") || str_eq(s, "!=") || str_eq(s, "<") ||
           str_eq(s, ">") || str_eq(s, "<=") || str_eq(s, ">=");
}

static Value parse_expr(void) {
    Value l = parse_sum();
    if (!err && toks[pos].kind == T_OP && is_cmp_op(toks[pos].text)) {
        char op[3];
        str_copy(op, toks[pos].text, 3);
        pos++;
        Value r = parse_sum();
        if (err) return l;

        int c;
        if (!l.is_str && !r.is_str) {
            c = (l.num > r.num) - (l.num < r.num);
        } else {
            char x[MAX_STR], y[MAX_STR];
            to_text(&l, x);
            to_text(&r, y);
            c = str_cmp(x, y);
            c = (c > 0) - (c < 0);
        }

        int res;
        if (str_eq(op, "==")) res = (c == 0);
        else if (str_eq(op, "!=")) res = (c != 0);
        else if (str_eq(op, "<")) res = (c < 0);
        else if (str_eq(op, ">")) res = (c > 0);
        else if (str_eq(op, "<=")) res = (c <= 0);
        else res = (c >= 0);
        return make_int(res);
    }
    return l;
}

/* ---------- statements ---------- */
static void print_value(const Value *v) {
    char buf[MAX_STR];
    to_text(v, buf);
    print(buf);
}

static void statement(void) {
    pos = 0;
    if (toks[0].kind == T_END) return;

    /* NAME = expression */
    if (toks[0].kind == T_ID && toks[1].kind == T_OP && str_eq(toks[1].text, "=")) {
        char name[NAME_MAX];
        str_copy(name, toks[0].text, NAME_MAX);
        pos = 2;
        Value v = parse_expr();
        if (err) return;
        if (toks[pos].kind != T_END) { fail("SyntaxError: ", "invalid syntax", ""); return; }

        Var *var = find_var(name);
        for (int i = 0; i < MAX_VARS && !var; i++) {
            if (!vars[i].used) {
                vars[i].used = 1;
                str_copy(vars[i].name, name, NAME_MAX);
                var = &vars[i];
            }
        }
        if (!var) { fail("MemoryError: ", "too many variables", ""); return; }
        var->v = v;
        return;
    }

    /* print(a, b, ...) */
    if (toks[0].kind == T_ID && str_eq(toks[0].text, "print") && toks[1].kind == T_LP) {
        pos = 2;
        int first = 1;
        if (toks[pos].kind != T_RP) {
            for (;;) {
                Value v = parse_expr();
                if (err) return;
                if (!first) print(" ");
                first = 0;
                print_value(&v);
                if (toks[pos].kind != T_COMMA) break;
                pos++;
            }
        }
        if (toks[pos].kind != T_RP) { fail("SyntaxError: ", "expected ')'", ""); return; }
        pos++;
        if (toks[pos].kind != T_END) { fail("SyntaxError: ", "invalid syntax", ""); return; }
        newline();
        return;
    }

    /* bare expression: show its value */
    Value v = parse_expr();
    if (err) return;
    if (toks[pos].kind != T_END) { fail("SyntaxError: ", "invalid syntax", ""); return; }
    print_value(&v);
    newline();
}

/* ---------- public API ---------- */
void tinypy_run_line(const char *line) {
    err = 0;
    tokenize(line);
    if (!err) statement();
    if (err) println(errmsg);
}

void tinypy_repl(void) {
    char buf[128];
    println("tinypy 0.1 - type code and press ENTER. Type exit to leave.");
    for (;;) {
        print(">>> ");
        read_line(buf, sizeof buf);
        if (str_eq(buf, "exit")) break;
        if (buf[0] == '\0') continue;
        tinypy_run_line(buf);
    }
    println("Left tinypy.");
}
