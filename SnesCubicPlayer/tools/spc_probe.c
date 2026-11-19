/*
 * spc_probe: runs a saved SPC700 image offline and reports how the driver uses the DSP and
 * the ports. tools/spc_probe.py builds the images and reads the JSON, and tools/spc_hook.py
 * uses the sites to choose where the track-switching hook goes.
 *
 * Usage: spc_probe IMAGE CYCLES [port<i>=<hex>]... [run=<cycles>]
 *   IMAGE: 65676 bytes: 64 KB RAM, 128 DSP registers, PCl PCh A X Y SP PSW pad, 4 SNES->SPC
 *          port latches.
 *   Runs CYCLES, then sets the SNES->SPC port latches from the port<i> arguments, then runs
 *   the run= cycles more. Prints one JSON object.
 *
 * Opcode timing (the cycle table) and operand order come from Anomie's SPC700 documentation.
 * Operands are stored last to first ("OP dest,src" is "OP src dest"). Timers 0 and 1 tick
 * every 128 cycles and timer 2 every 16. Interrupts are not modelled (the SPC700 driver never
 * gets one on the SNES), and the IPL ROM is not present: reaching $FFC0 with the ROM enabled
 * is reported as ipl=1 and stops the run.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define RAM_SIZE 65536
#define DSP_SIZE 128
#define IMAGE_SIZE (RAM_SIZE + DSP_SIZE + 8 + 4)
#define IMAGE_REGS (RAM_SIZE + DSP_SIZE)
#define IMAGE_PORTS (IMAGE_REGS + 8)
#define IPL_ENTRY 0xFFC0
#define TIMER_VECTOR 0xFFDE

enum { F_C = 0x01, F_Z = 0x02, F_I = 0x04, F_H = 0x08, F_B = 0x10, F_P = 0x20, F_V = 0x40, F_N = 0x80 };
enum { K_OR, K_AND, K_EOR, K_CMP, K_ADC, K_SBC };
enum { U_ASL, U_ROL, U_LSR, U_ROR, U_INC, U_DEC };

/* Cycles per opcode (not taken; a taken branch adds 2). From Anomie's SPC700 documentation. */
static const uint8_t CYC[256] = {
    2, 8, 4, 5, 3, 4, 3, 6, 2, 6, 5, 4, 5, 4, 6, 8,
    2, 8, 4, 5, 4, 5, 5, 6, 5, 5, 6, 5, 2, 2, 4, 6,
    2, 8, 4, 5, 3, 4, 3, 6, 2, 6, 5, 4, 5, 4, 5, 4,
    2, 8, 4, 5, 4, 5, 5, 6, 5, 5, 6, 5, 2, 2, 3, 8,
    2, 8, 4, 5, 3, 4, 3, 6, 2, 6, 4, 4, 5, 4, 6, 6,
    2, 8, 4, 5, 4, 5, 5, 6, 5, 5, 4, 5, 2, 2, 4, 3,
    2, 8, 4, 5, 3, 4, 3, 6, 2, 6, 4, 4, 5, 4, 5, 5,
    2, 8, 4, 5, 4, 5, 5, 6, 5, 5, 5, 5, 2, 2, 3, 6,
    2, 8, 4, 5, 3, 4, 3, 6, 2, 6, 5, 4, 5, 2, 4, 5,
    2, 8, 4, 5, 4, 5, 5, 6, 5, 5, 5, 5, 2, 2, 12, 5,
    3, 8, 4, 5, 3, 4, 3, 6, 2, 6, 4, 4, 5, 2, 4, 4,
    2, 8, 4, 5, 4, 5, 5, 6, 5, 5, 5, 5, 2, 2, 3, 4,
    3, 8, 4, 5, 4, 5, 4, 7, 2, 5, 6, 4, 5, 2, 4, 9,
    2, 8, 4, 5, 5, 6, 6, 7, 4, 5, 5, 5, 2, 2, 6, 3,
    2, 8, 4, 5, 3, 4, 3, 6, 2, 4, 5, 3, 4, 3, 4, 3,
    2, 8, 4, 5, 4, 5, 5, 6, 3, 4, 5, 4, 2, 2, 4, 3,
};

static uint8_t ram[RAM_SIZE];
static uint8_t dsp[DSP_SIZE];
static uint8_t dsp_addr;
static uint8_t latch_in[4], latch_out[4];
static int ipl_on, ipl_entered, halted;
static int t_on[3], t_target[3], t_s0[3], t_s1[3], t_cnt[3];
static uint16_t PC;
static uint8_t A, X, Y, SP, PSW;
static uint16_t cur_pc;
static int taken, phase2;
static uint64_t cycles_total, late_from;
static uint64_t dsp_writes, dsp_writes_phase2;
static uint32_t dsp_hits[RAM_SIZE], dsp_late[RAM_SIZE], port_hits[RAM_SIZE], exec_hits[RAM_SIZE];
static uint8_t target_seen[RAM_SIZE];
static uint8_t touched[RAM_SIZE];                 /* CPU accesses (fetch, read, write, stack) */
#define RING 200
static uint16_t ring_pc[RING];
static uint8_t ring_op[RING];
static unsigned ring_at;

static void set_nz(uint8_t v) {
    PSW = (uint8_t)((PSW & ~(F_N | F_Z)) | (v & F_N) | (v == 0 ? F_Z : 0));
}

static void set_flag(uint8_t f, int on) {
    if (on) PSW |= f;
    else PSW &= (uint8_t)~f;
}

static uint16_t dp_addr(uint8_t d) { return (uint16_t)(((PSW & F_P) ? 0x100 : 0) | d); }

static void record_dsp(void) {
    dsp_writes++;
    dsp_hits[cur_pc]++;
    if (cycles_total >= late_from) dsp_late[cur_pc]++;
    if (phase2) dsp_writes_phase2++;
}

static uint8_t io_read(uint16_t a) {
    switch (a) {
    case 0xF2: return dsp_addr;
    case 0xF3: return dsp[dsp_addr & 0x7F];
    case 0xF4: case 0xF5: case 0xF6: case 0xF7:
        port_hits[cur_pc]++;
        return latch_in[a - 0xF4];
    case 0xFD: case 0xFE: case 0xFF: {
        int t = a - 0xFD;
        uint8_t v = (uint8_t)(t_cnt[t] & 0x0F);
        t_cnt[t] = 0;
        return v;
    }
    case 0xF0: case 0xF1: case 0xFA: case 0xFB: case 0xFC:
        return 0;                                /* write-only registers read back as 0 */
    default:
        return ram[a];
    }
}

static void io_write(uint16_t a, uint8_t v) {
    switch (a) {
    case 0xF1:
        for (int t = 0; t < 3; t++) {
            int on = (v >> t) & 1;
            if (on && !t_on[t]) t_s0[t] = t_s1[t] = t_cnt[t] = 0;
            t_on[t] = on;
        }
        if (v & 0x10) latch_in[0] = latch_in[1] = 0;
        if (v & 0x20) latch_in[2] = latch_in[3] = 0;
        ipl_on = (v >> 7) & 1;
        return;
    case 0xF2:
        dsp_addr = v;
        record_dsp();
        return;
    case 0xF3:
        record_dsp();
        if (dsp_addr < 0x80) dsp[dsp_addr] = v;
        return;
    case 0xF4: case 0xF5: case 0xF6: case 0xF7:
        latch_out[a - 0xF4] = v;
        ram[a] = v;
        return;
    case 0xFA: case 0xFB: case 0xFC:
        t_target[a - 0xFA] = v;
        ram[a] = v;
        return;
    case 0xFD: case 0xFE: case 0xFF:
        return;                                  /* counters are read-only */
    default:
        ram[a] = v;
        return;
    }
}

static uint8_t rd(uint16_t a) {
    touched[a] = 1;
    return (a & 0xFFF0) == 0x00F0 ? io_read(a) : ram[a];
}

static void wr(uint16_t a, uint8_t v) {
    touched[a] = 1;
    if ((a & 0xFFF0) == 0x00F0) io_write(a, v);
    else ram[a] = v;
}

static uint8_t fetch(void) {
    uint8_t v = rd(PC);
    PC++;
    return v;
}

static uint16_t fetch16(void) {
    uint8_t lo = fetch();
    uint8_t hi = fetch();
    return (uint16_t)(lo | (hi << 8));
}

static uint16_t rd16_dp(uint8_t d) {
    return (uint16_t)(rd(dp_addr(d)) | (rd(dp_addr((uint8_t)(d + 1))) << 8));
}

static void push(uint8_t v) {
    touched[0x100 | SP] = 1;
    ram[0x100 | SP] = v;
    SP--;
}

static uint8_t pop(void) {
    SP++;
    touched[0x100 | SP] = 1;
    return ram[0x100 | SP];
}

static void push16(uint16_t v) {
    push((uint8_t)(v >> 8));
    push((uint8_t)v);
}

static uint16_t pop16(void) {
    uint8_t lo = pop();
    uint8_t hi = pop();
    return (uint16_t)(lo | (hi << 8));
}

static void jump(uint16_t target) {
    PC = target;
    target_seen[target] = 1;
}

static uint8_t adc(uint8_t a, uint8_t b) {
    int c = (PSW & F_C) ? 1 : 0;
    int r = a + b + c;
    set_flag(F_H, ((a & 0xF) + (b & 0xF) + c) > 0xF);
    set_flag(F_V, ((~(a ^ b)) & (a ^ r) & 0x80) != 0);
    set_flag(F_C, r > 0xFF);
    uint8_t res = (uint8_t)r;
    set_nz(res);
    return res;
}

static uint8_t alu(int k, uint8_t a, uint8_t b) {
    switch (k) {
    case K_OR: a |= b; set_nz(a); return a;
    case K_AND: a &= b; set_nz(a); return a;
    case K_EOR: a ^= b; set_nz(a); return a;
    case K_CMP:
        set_flag(F_C, a >= b);
        set_nz((uint8_t)(a - b));
        return a;
    case K_ADC: return adc(a, b);
    default: return adc(a, (uint8_t)~b);         /* SBC: a + ~b + C */
    }
}

static uint8_t unary(int k, uint8_t v) {
    int c = (PSW & F_C) ? 1 : 0;
    switch (k) {
    case U_ASL: set_flag(F_C, v & 0x80); v = (uint8_t)(v << 1); break;
    case U_ROL: set_flag(F_C, v & 0x80); v = (uint8_t)((v << 1) | c); break;
    case U_LSR: set_flag(F_C, v & 1); v = (uint8_t)(v >> 1); break;
    case U_ROR: set_flag(F_C, v & 1); v = (uint8_t)((v >> 1) | (c << 7)); break;
    case U_INC: v++; break;
    default: v--; break;
    }
    set_nz(v);
    return v;
}

static void tick(int c) {
    for (int t = 0; t < 3; t++) {
        if (!t_on[t]) continue;
        int period = t == 2 ? 16 : 128;
        t_s0[t] += c;
        while (t_s0[t] >= period) {
            t_s0[t] -= period;
            t_s1[t]++;
            int target = t_target[t] ? t_target[t] : 256;
            if (t_s1[t] >= target) {
                t_s1[t] = 0;
                t_cnt[t] = (t_cnt[t] + 1) & 0x0F;
            }
        }
    }
}

/* Addressing modes that read a second operand. Each fetches its operand bytes in order. */
static uint16_t a_dpx(void) { return dp_addr((uint8_t)(fetch() + X)); }
static uint16_t a_dpy(void) { return dp_addr((uint8_t)(fetch() + Y)); }
static uint16_t a_indx(void) { return dp_addr(X); }
static uint16_t a_indirect_dpx(void) {
    uint8_t d = (uint8_t)(fetch() + X);
    return rd16_dp(d);
}
static uint16_t a_indirect_dpy(void) {
    uint8_t d = fetch();
    return (uint16_t)(rd16_dp(d) + Y);
}

/* ALU operations on A (lo 4..8) and on dp/(X),(Y) (lo 9), for hi 0..B. */
static void alu_group(uint8_t op) {
    int hi = op >> 4, lo = op & 0x0F;
    int k = hi >> 1;
    int odd = hi & 1;
    if (lo == 9) {
        if (!odd) {                                   /* OP dd,ds: stored "ds dd" */
            uint8_t s = rd(dp_addr(fetch()));
            uint16_t d = dp_addr(fetch());
            uint8_t r = alu(k, rd(d), s);
            if (k != K_CMP) wr(d, r);
        } else {                                      /* OP (X),(Y) */
            uint8_t s = rd(dp_addr(Y));
            uint16_t d = dp_addr(X);
            uint8_t r = alu(k, rd(d), s);
            if (k != K_CMP) wr(d, r);
        }
    } else if (lo == 8) {
        if (!odd) {                                   /* OP A,#i */
            A = alu(k, A, fetch());
        } else {                                      /* OP d,#i: stored "i d" */
            uint8_t imm = fetch();
            uint16_t d = dp_addr(fetch());
            uint8_t r = alu(k, rd(d), imm);
            if (k != K_CMP) wr(d, r);
        }
    } else {                                          /* OP A,src */
        uint8_t v;
        switch (lo) {
        case 4: v = rd(odd ? a_dpx() : dp_addr(fetch())); break;
        case 5: v = rd(odd ? (uint16_t)(fetch16() + X) : fetch16()); break;
        case 6: v = rd(odd ? (uint16_t)(fetch16() + Y) : a_indx()); break;
        default: v = rd(odd ? a_indirect_dpy() : a_indirect_dpx()); break;
        }
        A = alu(k, A, v);
    }
}

/* MOV-family and the other ops with hi C..F in the lo 4..9 columns. */
static int mov_group(uint8_t op) {
    switch (op) {
    case 0xC4: wr(dp_addr(fetch()), A); return 1;
    case 0xC5: wr(fetch16(), A); return 1;
    case 0xC6: wr(dp_addr(X), A); return 1;
    case 0xC7: wr(a_indirect_dpx(), A); return 1;
    case 0xC8: alu(K_CMP, X, fetch()); return 1;
    case 0xC9: wr(fetch16(), X); return 1;
    case 0xD4: wr(a_dpx(), A); return 1;
    case 0xD5: wr((uint16_t)(fetch16() + X), A); return 1;
    case 0xD6: wr((uint16_t)(fetch16() + Y), A); return 1;
    case 0xD7: wr(a_indirect_dpy(), A); return 1;
    case 0xD8: wr(dp_addr(fetch()), X); return 1;
    case 0xD9: wr(a_dpy(), X); return 1;
    case 0xE4: A = rd(dp_addr(fetch())); set_nz(A); return 1;
    case 0xE5: A = rd(fetch16()); set_nz(A); return 1;
    case 0xE6: A = rd(dp_addr(X)); set_nz(A); return 1;
    case 0xE7: A = rd(a_indirect_dpx()); set_nz(A); return 1;
    case 0xE8: A = fetch(); set_nz(A); return 1;
    case 0xE9: X = rd(fetch16()); set_nz(X); return 1;
    case 0xF4: A = rd(a_dpx()); set_nz(A); return 1;
    case 0xF5: A = rd((uint16_t)(fetch16() + X)); set_nz(A); return 1;
    case 0xF6: A = rd((uint16_t)(fetch16() + Y)); set_nz(A); return 1;
    case 0xF7: A = rd(a_indirect_dpy()); set_nz(A); return 1;
    case 0xF8: X = rd(dp_addr(fetch())); set_nz(X); return 1;
    case 0xF9: X = rd(a_dpy()); set_nz(X); return 1;
    default: break;
    }
    return 0;
}

/* Bit operations on memory: the 16-bit operand is a 13-bit address and a 3-bit bit number. */
static uint16_t mem_bit_addr(uint16_t w) { return w & 0x1FFF; }
static uint8_t mem_bit_no(uint16_t w) { return (uint8_t)(w >> 13); }

static void exec(uint8_t op) {
    int hi = op >> 4, lo = op & 0x0F;
    if (lo >= 4 && lo <= 9 && hi <= 0xB) { alu_group(op); return; }
    if (lo >= 4 && lo <= 9 && mov_group(op)) return;
    if (lo == 1) {                                    /* TCALLn */
        uint16_t vec = (uint16_t)(TIMER_VECTOR - 2 * hi);
        push16(PC);
        jump((uint16_t)(rd(vec) | (rd((uint16_t)(vec + 1)) << 8)));
        return;
    }
    if (lo == 2) {                                    /* SET1 / CLR1 dp.bit */
        uint16_t d = dp_addr(fetch());
        uint8_t mask = (uint8_t)(1 << (hi >> 1));
        uint8_t v = rd(d);
        wr(d, (uint8_t)((hi & 1) ? (v & ~mask) : (v | mask)));
        return;
    }
    if (lo == 3) {                                    /* BBS / BBC dp.bit,r */
        uint16_t d = dp_addr(fetch());
        uint8_t r = fetch();
        int bit = (rd(d) >> (hi >> 1)) & 1;
        int want = (hi & 1) ? 0 : 1;
        if (bit == want) { jump((uint16_t)(PC + (int8_t)r)); taken = 1; }
        return;
    }
    if (lo == 0xB) {
        switch (hi) {
        case 0x0: case 0x2: case 0x4: case 0x6: {     /* ASL/ROL/LSR/ROR dp */
            uint16_t d = dp_addr(fetch());
            wr(d, unary(hi >> 1, rd(d)));
            return;
        }
        case 0x1: case 0x3: case 0x5: case 0x7: {     /* ... dp+X */
            uint16_t d = a_dpx();
            wr(d, unary(hi >> 1, rd(d)));
            return;
        }
        case 0x8: { uint16_t d = dp_addr(fetch()); wr(d, unary(U_DEC, rd(d))); return; }
        case 0x9: { uint16_t d = a_dpx(); wr(d, unary(U_DEC, rd(d))); return; }
        case 0xA: { uint16_t d = dp_addr(fetch()); wr(d, unary(U_INC, rd(d))); return; }
        case 0xB: { uint16_t d = a_dpx(); wr(d, unary(U_INC, rd(d))); return; }
        case 0xC: wr(dp_addr(fetch()), Y); return;     /* MOV dp,Y */
        case 0xD: wr(a_dpx(), Y); return;              /* MOV dp+X,Y */
        case 0xE: Y = rd(dp_addr(fetch())); set_nz(Y); return;
        default: Y = rd(a_dpx()); set_nz(Y); return;   /* MOV Y,dp+X */
        }
    }
    if (lo == 0xC) {
        switch (hi) {
        case 0x0: case 0x2: case 0x4: case 0x6: {     /* ASL/ROL/LSR/ROR !a */
            uint16_t a = fetch16();
            wr(a, unary(hi >> 1, rd(a)));
            return;
        }
        case 0x1: case 0x3: case 0x5: case 0x7:       /* ... A */
            A = unary(hi >> 1, A);
            return;
        case 0x8: { uint16_t a = fetch16(); wr(a, unary(U_DEC, rd(a))); return; }
        case 0x9: A = unary(U_DEC, A); return;
        case 0xA: { uint16_t a = fetch16(); wr(a, unary(U_INC, rd(a))); return; }
        case 0xB: A = unary(U_INC, A); return;
        case 0xC: wr(fetch16(), Y); return;           /* MOV !a,Y */
        case 0xD: Y = unary(U_DEC, Y); return;
        case 0xE: Y = rd(fetch16()); set_nz(Y); return;
        default: Y = unary(U_INC, Y); return;
        }
    }
    if (lo == 0xD) {
        switch (hi) {
        case 0x0: push(PSW); return;
        case 0x1: X = unary(U_DEC, X); return;
        case 0x2: push(A); return;
        case 0x3: X = unary(U_INC, X); return;
        case 0x4: push(X); return;
        case 0x5: X = A; set_nz(X); return;
        case 0x6: push(Y); return;
        case 0x7: A = X; set_nz(A); return;
        case 0x8: Y = fetch(); set_nz(Y); return;
        case 0x9: X = SP; set_nz(X); return;
        case 0xA: alu(K_CMP, Y, fetch()); return;
        case 0xB: SP = X; return;
        case 0xC: X = fetch(); set_nz(X); return;
        case 0xD: A = Y; set_nz(A); return;
        case 0xE: set_flag(F_C, !(PSW & F_C)); return; /* NOTC */
        default: Y = A; set_nz(Y); return;
        }
    }
    if (lo == 0xE) {
        switch (hi) {
        case 0x0: {                                   /* TSET1 !a */
            uint16_t a = fetch16();
            uint8_t v = rd(a);
            set_nz((uint8_t)(A - v));
            wr(a, v | A);
            return;
        }
        case 0x1: alu(K_CMP, X, rd(fetch16())); return;
        case 0x2: {                                   /* CBNE dp,r */
            uint8_t v = rd(dp_addr(fetch()));
            uint8_t r = fetch();
            if (A != v) { jump((uint16_t)(PC + (int8_t)r)); taken = 1; }
            return;
        }
        case 0x3: alu(K_CMP, X, rd(dp_addr(fetch()))); return;
        case 0x4: {                                   /* TCLR1 !a */
            uint16_t a = fetch16();
            uint8_t v = rd(a);
            set_nz((uint8_t)(A - v));
            wr(a, v & (uint8_t)~A);
            return;
        }
        case 0x5: alu(K_CMP, Y, rd(fetch16())); return;
        case 0x6: {                                   /* DBNZ dp,r */
            uint16_t d = dp_addr(fetch());
            uint8_t r = fetch();
            uint8_t v = (uint8_t)(rd(d) - 1);
            wr(d, v);
            if (v != 0) { jump((uint16_t)(PC + (int8_t)r)); taken = 1; }
            return;
        }
        case 0x7: alu(K_CMP, Y, rd(dp_addr(fetch()))); return;
        case 0x8: PSW = pop(); return;
        case 0x9: {                                   /* DIV YA,X (doc algorithm) */
            uint32_t yva = (uint32_t)(Y << 8 | A);
            uint32_t x = (uint32_t)X << 9;
            int h = (X & 0xF) <= (Y & 0xF);
            for (int i = 0; i < 9; i++) {
                yva = ((yva << 1) | (yva >> 16)) & 0x1FFFF;
                if (yva > x) yva ^= 1;
                if (yva & 1) yva = (yva - x) & 0x1FFFF;
            }
            A = (uint8_t)(yva & 0xFF);
            Y = (uint8_t)((yva >> 9) & 0xFF);
            set_flag(F_V, (yva >> 8) & 1);
            set_flag(F_H, h);
            set_nz(A);
            return;
        }
        case 0xA: A = pop(); set_nz(A); return;
        case 0xB: {                                   /* DAS */
            if (!(PSW & F_C) || A > 0x99) { A = (uint8_t)(A - 0x60); set_flag(F_C, 0); }
            if (!(PSW & F_H) || (A & 0xF) > 9) A = (uint8_t)(A - 6);
            set_nz(A);
            return;
        }
        case 0xC: X = pop(); set_nz(X); return;
        case 0xD: {                                   /* CBNE dp+X,r */
            uint8_t v = rd(a_dpx());
            uint8_t r = fetch();
            if (A != v) { jump((uint16_t)(PC + (int8_t)r)); taken = 1; }
            return;
        }
        case 0xE: Y = pop(); set_nz(Y); return;
        default: {                                    /* DBNZ Y,r */
            uint8_t r = fetch();
            Y = (uint8_t)(Y - 1);
            if (Y != 0) { jump((uint16_t)(PC + (int8_t)r)); taken = 1; }
            return;
        }
        }
    }
    if (lo == 0xF) {
        switch (hi) {
        case 0x0: {                                   /* BRK */
            push16(PC);
            push(PSW);
            set_flag(F_B, 1);
            set_flag(F_I, 0);
            jump((uint16_t)(rd(TIMER_VECTOR) | (rd(TIMER_VECTOR + 1) << 8)));
            return;
        }
        case 0x1: { uint16_t a = (uint16_t)(fetch16() + X); jump(rd(a) | (rd((uint16_t)(a + 1)) << 8)); return; }
        case 0x2: { uint8_t r = fetch(); jump((uint16_t)(PC + (int8_t)r)); taken = 1; return; }
        case 0x3: { uint16_t a = fetch16(); push16(PC); jump(a); return; }
        case 0x4: { uint8_t u = fetch(); push16(PC); jump((uint16_t)(0xFF00 | u)); return; }
        case 0x5: jump(fetch16()); return;
        case 0x6: jump(pop16()); return;
        case 0x7: PSW = pop(); jump(pop16()); return;
        case 0x8: { uint8_t v = fetch(); uint16_t d = dp_addr(fetch()); wr(d, v); return; }
        case 0x9: A = (uint8_t)((A >> 4) | (A << 4)); set_nz(A); return;   /* XCN */
        case 0xA: wr(dp_addr(X), A); X++; return;     /* MOV (X)+,A */
        case 0xB: A = rd(dp_addr(X)); X++; set_nz(A); return;  /* MOV A,(X)+ */
        case 0xC: {                                   /* MUL YA */
            uint16_t ya = (uint16_t)(Y * A);
            A = (uint8_t)ya;
            Y = (uint8_t)(ya >> 8);
            set_nz(Y);
            return;
        }
        case 0xD: {                                   /* DAA */
            if ((PSW & F_C) || A > 0x99) { A = (uint8_t)(A + 0x60); set_flag(F_C, 1); }
            if ((PSW & F_H) || (A & 0xF) > 9) A = (uint8_t)(A + 6);
            set_nz(A);
            return;
        }
        case 0xE: halted = 1; return;                 /* SLEEP */
        default: halted = 1; return;                  /* STOP */
        }
    }
    /* lo 0 (NOP and the branches and flag ops), and lo A (the word and bit ops). */
    if (lo == 0xA) {
        switch (hi) {
        case 0x0: { uint16_t w = fetch16(); uint8_t b = mem_bit_no(w); set_flag(F_C, (PSW & F_C) | ((rd(mem_bit_addr(w)) >> b) & 1)); return; }
        case 0x2: { uint16_t w = fetch16(); uint8_t b = mem_bit_no(w); set_flag(F_C, (PSW & F_C) | (!((rd(mem_bit_addr(w)) >> b) & 1))); return; }
        case 0x4: { uint16_t w = fetch16(); uint8_t b = mem_bit_no(w); set_flag(F_C, (PSW & F_C) & ((rd(mem_bit_addr(w)) >> b) & 1)); return; }
        case 0x6: { uint16_t w = fetch16(); uint8_t b = mem_bit_no(w); set_flag(F_C, (PSW & F_C) & (!((rd(mem_bit_addr(w)) >> b) & 1))); return; }
        case 0x8: { uint16_t w = fetch16(); uint8_t b = mem_bit_no(w); set_flag(F_C, (PSW & F_C) ^ ((rd(mem_bit_addr(w)) >> b) & 1)); return; }
        case 0xA: { uint16_t w = fetch16(); set_flag(F_C, (rd(mem_bit_addr(w)) >> mem_bit_no(w)) & 1); return; }
        case 0xC: {                                   /* MOV1 m.b,C */
            uint16_t w = fetch16();
            uint16_t a = mem_bit_addr(w);
            uint8_t b = mem_bit_no(w);
            uint8_t v = rd(a);
            v = (uint8_t)((v & ~(1 << b)) | ((PSW & F_C) << b));
            wr(a, v);
            return;
        }
        case 0xE: {                                   /* NOT1 m.b */
            uint16_t w = fetch16();
            uint16_t a = mem_bit_addr(w);
            wr(a, (uint8_t)(rd(a) ^ (1 << mem_bit_no(w))));
            return;
        }
        case 0xF: {                                   /* MOV dd,ds: stored "ds dd" */
            uint8_t s = fetch();
            uint8_t d = fetch();
            wr(dp_addr(d), rd(dp_addr(s)));
            return;
        }
        case 0x1: case 0x3: {                         /* DECW / INCW dp */
            uint8_t d = fetch();
            uint16_t w = (uint16_t)(rd16_dp(d) + (hi == 0x3 ? 1 : 0xFFFF));
            wr(dp_addr(d), (uint8_t)w);
            wr(dp_addr((uint8_t)(d + 1)), (uint8_t)(w >> 8));
            set_flag(F_N, w & 0x8000);
            set_flag(F_Z, w == 0);
            return;
        }
        case 0x5: {                                   /* CMPW YA,dp */
            uint16_t ya = (uint16_t)(Y << 8 | A);
            uint16_t m = rd16_dp(fetch());
            uint16_t r = (uint16_t)(ya - m);
            set_flag(F_C, ya >= m);
            set_flag(F_N, r & 0x8000);
            set_flag(F_Z, r == 0);
            return;
        }
        case 0x7: case 0x9: {                         /* ADDW / SUBW YA,dp */
            uint16_t ya = (uint16_t)(Y << 8 | A);
            uint16_t m = rd16_dp(fetch());
            uint16_t r;
            if (hi == 0x7) {
                int c = ((A + (m & 0xFF)) > 0xFF) ? 1 : 0;
                r = (uint16_t)(ya + m);
                set_flag(F_H, ((Y & 0xF) + ((m >> 8) & 0xF) + c) > 0xF);
                set_flag(F_V, (~(ya ^ m)) & (ya ^ r) & 0x8000);
                set_flag(F_C, (uint32_t)ya + m > 0xFFFF);
            } else {
                int b = (A < (m & 0xFF)) ? 1 : 0;
                r = (uint16_t)(ya - m);
                set_flag(F_H, (Y & 0xF) >= (((m >> 8) & 0xF) + b));
                set_flag(F_V, (ya ^ m) & (ya ^ r) & 0x8000);
                set_flag(F_C, ya >= m);
            }
            set_flag(F_N, r & 0x8000);
            set_flag(F_Z, r == 0);
            A = (uint8_t)r;
            Y = (uint8_t)(r >> 8);
            return;
        }
        case 0xB: {                                   /* MOVW YA,dp */
            uint8_t d = fetch();
            A = rd(dp_addr(d));
            Y = rd(dp_addr((uint8_t)(d + 1)));
            set_flag(F_N, Y & 0x80);
            set_flag(F_Z, (A | Y) == 0);
            return;
        }
        case 0xD: {                                   /* MOVW dp,YA */
            uint8_t d = fetch();
            wr(dp_addr(d), A);
            wr(dp_addr((uint8_t)(d + 1)), Y);
            return;
        }
        default: return;
        }
    }
    switch (op) {
    case 0x00: return;                                /* NOP */
    case 0x10: case 0x30: case 0x50: case 0x70: case 0x90: case 0xB0: case 0xD0: case 0xF0: {
        uint8_t r = fetch();
        int cond;
        switch (op) {
        case 0x10: cond = !(PSW & F_N); break;        /* BPL */
        case 0x30: cond = PSW & F_N; break;           /* BMI */
        case 0x50: cond = !(PSW & F_V); break;        /* BVC */
        case 0x70: cond = PSW & F_V; break;           /* BVS */
        case 0x90: cond = !(PSW & F_C); break;        /* BCC */
        case 0xB0: cond = PSW & F_C; break;           /* BCS */
        case 0xD0: cond = !(PSW & F_Z); break;        /* BNE */
        default: cond = PSW & F_Z; break;             /* BEQ */
        }
        if (cond) { jump((uint16_t)(PC + (int8_t)r)); taken = 1; }
        return;
    }
    case 0x20: set_flag(F_P, 0); return;              /* CLRP */
    case 0x40: set_flag(F_P, 1); return;              /* SETP */
    case 0x60: set_flag(F_C, 0); return;              /* CLRC */
    case 0x80: set_flag(F_C, 1); return;              /* SETC */
    case 0xA0: set_flag(F_I, 1); return;              /* EI */
    case 0xC0: set_flag(F_I, 0); return;              /* DI */
    case 0xE0: set_flag(F_V, 0); set_flag(F_H, 0); return;   /* CLRV */
    default: return;
    }
}

static void step(void) {
    if (ipl_on && PC == IPL_ENTRY) {
        ipl_entered = 1;
        return;
    }
    cur_pc = PC;
    exec_hits[cur_pc]++;
    uint8_t op = fetch();
    ring_pc[ring_at % RING] = cur_pc;
    ring_op[ring_at % RING] = op;
    ring_at++;
    taken = 0;
    exec(op);
    int c = CYC[op] + (taken ? 2 : 0);
    cycles_total += (uint64_t)c;
    tick(c);
}

static void run(uint64_t budget) {
    uint64_t end = cycles_total + budget;
    while (cycles_total < end && !halted && !ipl_entered) step();
}

static void print_json(uint64_t c1, uint64_t c2) {
    printf("{\"cycles\":%llu,\"ipl\":%d,\"halted\":%d,\"pc\":%u,\"a\":%u,\"x\":%u,\"y\":%u,",
           (unsigned long long)(c1 + c2), ipl_entered, halted, PC, A, X, Y);
    printf("\"dsp_writes\":%llu,\"dsp_writes_after_poke\":%llu,",
           (unsigned long long)dsp_writes, (unsigned long long)dsp_writes_phase2);
    printf("\"latch_out\":[%u,%u,%u,%u],", latch_out[0], latch_out[1], latch_out[2], latch_out[3]);
    printf("\"dsp_sites\":[");
    int first = 1;
    for (int pc = 0; pc < RAM_SIZE; pc++) {
        if (!dsp_hits[pc]) continue;
        printf("%s[%d,%u,%u]", first ? "" : ",", pc, dsp_hits[pc], dsp_late[pc]);
        first = 0;
    }
    printf("],\"port_sites\":[");
    first = 1;
    for (int pc = 0; pc < RAM_SIZE; pc++) {
        if (!port_hits[pc]) continue;
        printf("%s[%d,%u]", first ? "" : ",", pc, port_hits[pc]);
        first = 0;
    }
    printf("],\"exec_sites\":[");
    first = 1;
    for (int pc = 0; pc < RAM_SIZE; pc++) {
        if (!exec_hits[pc]) continue;
        printf("%s[%d,%u]", first ? "" : ",", pc, exec_hits[pc]);
        first = 0;
    }
    printf("],\"targets\":[");
    first = 1;
    for (int pc = 0; pc < RAM_SIZE; pc++) {
        if (!target_seen[pc]) continue;
        printf("%s%d", first ? "" : ",", pc);
        first = 0;
    }
    printf("],\"free\":[");
    first = 1;
    for (int pc = 0; pc < RAM_SIZE;) {
        if (touched[pc]) {
            pc++;
            continue;
        }
        int start = pc;
        while (pc < RAM_SIZE && !touched[pc]) pc++;
        if (pc - start >= 16) {
            printf("%s[%d,%d]", first ? "" : ",", start, pc - start);
            first = 0;
        }
    }
    printf("],\"last\":[");
    unsigned n = ring_at < RING ? ring_at : RING;
    for (unsigned i = 0; i < n; i++) {
        unsigned k = (ring_at - n + i) % RING;
        printf("%s[%u,%u]", i ? "," : "", ring_pc[k], ring_op[k]);
    }
    printf("]}\n");
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: %s IMAGE CYCLES [port<i>=<hex>]... [run=<cycles>]\n", argv[0]);
        return 2;
    }
    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 1; }
    uint8_t image[IMAGE_SIZE];
    if (fread(image, 1, IMAGE_SIZE, f) != IMAGE_SIZE) { fprintf(stderr, "bad image size\n"); return 1; }
    fclose(f);
    memcpy(ram, image, RAM_SIZE);
    memcpy(dsp, image + RAM_SIZE, DSP_SIZE);
    PC = (uint16_t)(image[IMAGE_REGS] | (image[IMAGE_REGS + 1] << 8));
    A = image[IMAGE_REGS + 2];
    X = image[IMAGE_REGS + 3];
    Y = image[IMAGE_REGS + 4];
    SP = image[IMAGE_REGS + 5];
    PSW = image[IMAGE_REGS + 6];
    for (int i = 0; i < 4; i++) latch_in[i] = image[IMAGE_PORTS + i];
    for (int t = 0; t < 3; t++) t_on[t] = (ram[0xF1] >> t) & 1;

    uint64_t c1 = strtoull(argv[2], NULL, 10), c2 = 0;
    late_from = c1 / 2;
    run(c1);

    for (int i = 3; i < argc; i++) {
        if (strncmp(argv[i], "run=", 4) == 0) {
            c2 = strtoull(argv[i] + 4, NULL, 10);
        } else if (strncmp(argv[i], "port", 4) == 0 && argv[i][5] == '=') {
            int p = argv[i][4] - '0';
            if (p < 0 || p > 3) { fprintf(stderr, "bad port %s\n", argv[i]); return 2; }
            latch_in[p] = (uint8_t)strtoul(argv[i] + 6, NULL, 16);
        } else {
            fprintf(stderr, "bad argument %s\n", argv[i]);
            return 2;
        }
    }
    phase2 = 1;
    run(c2);
    print_json(c1, c2);
    return 0;
}
