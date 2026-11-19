// Forced include for the snes_spc build. Hooks carry the owning emulator pointer.
#pragma once
#include <stdint.h>

void spcx_dsp_log(void* owner, long clock, int reg, int value);
void spcx_ram_log(void* owner, long clock, int address, int value);
void spcx_cpu_trace(void* owner, long clock, unsigned pc, unsigned word);
void spcx_io_trace(void* owner, long clock, int address, int value, int write);
void spcx_dsp_read_trace(void* owner, long clock, int reg, int value);
int spcx_dsp_transform(void* owner, int reg, int value);

#define SPC_DSP_TRANSFORM_HOOK(reg, value) \
    spcx_dsp_transform((void*) this, (int) (reg), (int) (value))

#define SPC_DSP_WRITE_HOOK(clock, reg, value) \
    spcx_dsp_log((void*) this, (long) (clock), (int) (reg), (int) (value))
#define SPC_RAM_WRITE_HOOK(clock, address, value) \
    spcx_ram_log((void*) this, (long) (clock), (int) (address), (int) (value))
#define SPC_CPU_TRACE_HOOK(clock, pc, word) \
    spcx_cpu_trace((void*) this, (long) (clock), (unsigned) (pc), (unsigned) (word))
#define SPC_IO_TRACE_HOOK(clock, address, value, write) \
    spcx_io_trace((void*) this, (long) (clock), (int) (address), (int) (value), (write))
#define SPC_DSP_READ_HOOK(clock, reg, value) \
    spcx_dsp_read_trace((void*) this, (long) (clock), (int) (reg), (int) (value))
