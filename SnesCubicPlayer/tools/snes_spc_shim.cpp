// C interface to snes_spc for tools/spc_accurate.py.
#include <stdint.h>
#include <string.h>
#include <algorithm>
#include <cmath>
#include <complex>
#include <map>
#include <sstream>
#include <tuple>
#include <vector>
#include "snes_spc/SNES_SPC.h"
#include "snes_spc_hook.h"

namespace {
enum { OUT_SAMPLES = 1 << 14, MAX_LOG_EVENTS_DEFAULT = 2000000 };

struct Event {
    uint64_t clock;
    uint16_t address;
    uint8_t value;
    uint8_t kind;  // 0 DSP write, 1 CPU RAM write, 2 frame RAM snapshot delta
};

enum { UNKNOWN_PC = 0x10000 };
struct Execution {
    uint64_t count = 0;
    unsigned first = 0, last = 0;
};
struct Observation {
    uint64_t count = 0, first = 0, last = 0, max_gap = 0;
    uint64_t values[4] = {};
};
struct Call {
    unsigned site, entry, resume;
};
using Site = std::tuple<unsigned, unsigned, unsigned, unsigned, unsigned>;

struct Handle {
    SNES_SPC spc;
    SNES_SPC::sample_t out[OUT_SAMPLES];
    uint64_t clock_base = 0;
    bool logging = false;
    size_t max_events = MAX_LOG_EVENTS_DEFAULT;
    size_t dropped = 0;
    std::vector<Event> events;
    std::vector<uint8_t> last_ram;
    bool tracing = false;
    size_t max_sites = 0;
    uint64_t trace_dropped = 0, context_resets = 0;
    unsigned pc = UNKNOWN_PC, previous_op = 0;
    std::vector<Execution> execution;
    std::map<Site, Observation> sites;
    std::vector<Call> calls;
    std::string trace_json;
    int reference_gain = -1;
    uint8_t reference_shadow[4] = {};
};

const int mixer_registers[4] = {0x0C, 0x1C, 0x2C, 0x3C};

int reference_scaled(int value, int level) {
    int signed_value = value < 128 ? value : value - 256;
    int magnitude = std::abs(signed_value) * level / 16;
    return (signed_value < 0 ? -magnitude : magnitude) & 255;
}

Handle* owner_handle(void* owner) {
    return reinterpret_cast<Handle*>(owner);
}

void observe(Handle* h, long clock, unsigned kind, unsigned address, unsigned value) {
    if (!h->tracing) return;
    int64_t absolute = (int64_t) h->clock_base + clock;
    if (absolute < 0 || h->pc == UNKNOWN_PC) {
        ++h->trace_dropped;
        return;
    }
    Site key(kind, h->pc, address,
             h->calls.empty() ? UNKNOWN_PC : h->calls.back().site,
             h->calls.empty() ? UNKNOWN_PC : h->calls.back().entry);
    auto it = h->sites.find(key);
    if (it == h->sites.end()) {
        if (h->sites.size() >= h->max_sites) {
            ++h->trace_dropped;
            return;
        }
        it = h->sites.emplace(key, Observation{}).first;
    }
    Observation& o = it->second;
    uint64_t now = (uint64_t) absolute;
    if (!o.count) o.first = now;
    else if (now >= o.last) o.max_gap = std::max(o.max_gap, now - o.last);
    o.last = now;
    ++o.count;
    value &= 255;
    o.values[value / 64] |= uint64_t(1) << (value % 64);
}

void append_event(Handle* h, uint64_t clock, uint8_t kind, uint16_t address, uint8_t value) {
    if (!h || !h->logging) return;
    if (h->events.size() >= h->max_events) {
        ++h->dropped;
        return;
    }
    h->events.push_back(Event{clock, address, value, kind});
}

void capture_ram_delta(Handle* h, uint64_t clock) {
    if (!h->logging) return;
    uint8_t state[SNES_SPC::spc_file_size];
    h->spc.save_spc(state);
    const uint8_t* ram = state + 0x100;
    if (h->last_ram.size() != 0x10000) {
        h->last_ram.assign(ram, ram + 0x10000);
        return;
    }
    for (unsigned address = 0; address < 0x10000; ++address) {
        if (address >= 0xF0 && address <= 0xFF) continue;
        if (ram[address] != h->last_ram[address])
            append_event(h, clock, 2, (uint16_t) address, ram[address]);
    }
    h->last_ram.assign(ram, ram + 0x10000);
}

void copy_state_bytes(unsigned char** cursor, void* state, size_t size) {
    memcpy(*cursor, state, size);
    *cursor += size;
}
}

int spcx_dsp_transform(void* owner, int reg, int value) {
    Handle* h = owner_handle(owner);
    if (h->reference_gain < 0) return value;
    for (int i = 0; i < 4; ++i) {
        if (reg == mixer_registers[i]) {
            h->reference_shadow[i] = value;
            return reference_scaled(value, h->reference_gain);
        }
    }
    return value;
}

void spcx_dsp_log(void* owner, long clock, int reg, int value) {
    Handle* h = owner_handle(owner);
    observe(h, clock, reg < 0x80 ? 0 : 7, (unsigned) reg, (unsigned) value);
    if (!h || !h->logging) return;
    int64_t absolute = (int64_t) h->clock_base + clock;
    if (absolute < 0) {
        ++h->dropped;
        return;
    }
    append_event(h, (uint64_t) absolute, 0,
                 (uint16_t) (reg & 0x7F), (uint8_t) value);
}

void spcx_ram_log(void* owner, long clock, int address, int value) {
    Handle* h = owner_handle(owner);
    observe(h, clock, 4, (unsigned) address, (unsigned) value);
    if (!h || !h->logging) return;
    int64_t absolute = (int64_t) h->clock_base + clock;
    if (absolute < 0 || address < 0 || address > 0xFFFF) {
        ++h->dropped;
        return;
    }
    append_event(h, (uint64_t) absolute, 1,
                 (uint16_t) address, (uint8_t) value);
}

void spcx_io_trace(void* owner, long clock, int address, int value, int write) {
    observe(owner_handle(owner), clock, write ? 3 : 2, address, value);
}

void spcx_dsp_read_trace(void* owner, long clock, int reg, int value) {
    observe(owner_handle(owner), clock, 1, reg, value);
}

void spcx_cpu_trace(void* owner, long clock, unsigned pc, unsigned word) {
    Handle* h = owner_handle(owner);
    if (!h->tracing) return;
    pc &= 0xFFFF;
    if (h->pc != UNKNOWN_PC) {
        unsigned op = h->previous_op;
        if (op == 0x3F || op == 0x4F || (op & 15) == 1) {
            observe(h, clock, 5, pc, 0);
            unsigned length = op == 0x3F ? 3 : op == 0x4F ? 2 : 1;
            if (h->calls.size() == 256) {
                h->calls.clear();
                ++h->context_resets;
            }
            h->calls.push_back(Call{h->pc, pc, (h->pc + length) & 0xFFFF});
        } else if (op == 0x6F || op == 0x7F) {
            observe(h, clock, 6, pc, 0);
            if (!h->calls.empty()) {
                if (h->calls.back().resume != pc) {
                    h->calls.clear();
                    ++h->context_resets;
                } else h->calls.pop_back();
            }
        } else if (op == 0x0F) {
            // BRK/custom stack manipulation does not establish a normal call context.
            h->calls.clear();
            ++h->context_resets;
        }
    }
    h->pc = pc;
    h->previous_op = word & 255;
    Execution& e = h->execution[pc];
    if (!e.count) e.first = word;
    e.last = word;
    ++e.count;
}

extern "C" {

int spcx_spectrum(const short* pcm, long frames, const double* edges, int bands,
                  double full_scale, double range_db, unsigned char* output) {
    const int n = 2048;
    if (frames < n || bands != 29 || !std::isfinite(full_scale) || !std::isfinite(range_db)
        || full_scale <= 0 || range_db <= 0) return -1;
    for (int i = 0; i <= bands; ++i)
        if (!std::isfinite(edges[i]) || edges[i] < 0 || (i && edges[i] <= edges[i - 1]))
            return -1;
    std::vector<std::complex<double>> data(n);
    std::vector<double> window(n);
    double weight = 0;
    const double pi = std::acos(-1.0);
    for (int i = 0; i < n; ++i) {
        window[i] = 0.5 - 0.5 * std::cos(2 * pi * i / (n - 1));
        weight += window[i];
    }
    std::fill(output, output + bands, 0);
    for (int channel = 0; channel < 2; ++channel) {
        double mean = 0;
        for (int i = 0; i < n; ++i) mean += pcm[(frames - n + i) * 2 + channel] / 32768.0;
        mean /= n;
        for (int i = 0; i < n; ++i)
            data[i] = (pcm[(frames - n + i) * 2 + channel] / 32768.0 - mean) * window[i];
        for (int i = 1, j = 0; i < n; ++i) {
            int bit = n >> 1;
            for (; j & bit; bit >>= 1) j ^= bit;
            j ^= bit;
            if (i < j) std::swap(data[i], data[j]);
        }
        for (int size = 2; size <= n; size *= 2) {
            std::complex<double> step(std::cos(-2 * pi / size), std::sin(-2 * pi / size));
            for (int start = 0; start < n; start += size) {
                std::complex<double> w(1, 0);
                for (int k = 0; k < size / 2; ++k) {
                    auto u = data[start + k], v = data[start + k + size / 2] * w;
                    data[start + k] = u + v;
                    data[start + k + size / 2] = u - v;
                    w *= step;
                }
            }
        }
        const double df = 32000.0 / n, norm = 2.0 / weight;
        for (int band = 0; band < bands; ++band) {
            double power = 0;
            int first = std::max(1, (int) std::floor(edges[band] / df - 0.5));
            int last = std::min(n / 2, (int) std::ceil(edges[band + 1] / df + 0.5));
            for (int bin = first; bin <= last; ++bin) {
                double overlap = std::min(edges[band + 1], (bin + 0.5) * df)
                               - std::max(edges[band], (bin - 0.5) * df);
                if (overlap > 0) power += std::norm(data[bin]) * norm * norm * overlap / df;
            }
            double amplitude = std::sqrt(power);
            double steps = amplitude > 0
                ? 36 + 20 * std::log10(amplitude / full_scale) / (range_db / 36) : 0;
            int level = (int) std::lround(std::max(0.0, std::min(36.0, steps)) * 15 / 36);
            output[band] |= level << (channel == 0 ? 4 : 0);
        }
    }
    return 0;
}

void* spcx_new() {
    Handle* h = new Handle;
    h->spc.init();
    return h;
}

void spcx_delete(void* p) { delete (Handle*) p; }

int spcx_load(void* p, const void* data, long size) {
    Handle* h = (Handle*) p;
    h->clock_base = 0;
    h->logging = false;
    h->events.clear();
    h->last_ram.clear();
    h->dropped = 0;
    h->tracing = false;
    h->reference_gain = -1;
    return h->spc.load_spc(data, size) != 0;
}

int spcx_gain_reference(void* p, int level) {
    if (level < 0 || level > 16) return -1;
    Handle* h = (Handle*) p;
    if (h->reference_gain < 0) {
        uint8_t state[SNES_SPC::spc_file_size];
        h->spc.save_spc(state);
        for (int i = 0; i < 4; ++i)
            h->reference_shadow[i] = state[0x10100 + mixer_registers[i]];
    }
    h->reference_gain = level;
    for (int i = 0; i < 4; ++i)
        h->spc.debug_write_dsp(mixer_registers[i],
                              reference_scaled(h->reference_shadow[i], level));
    return 0;
}

void spcx_trace_begin(void* p, long max_sites) {
    Handle* h = (Handle*) p;
    h->execution.assign(0x10000, Execution{});
    h->sites.clear();
    h->calls.clear();
    h->trace_dropped = h->context_resets = 0;
    h->pc = UNKNOWN_PC;
    h->max_sites = (size_t) max_sites;
    h->tracing = true;
}

void spcx_trace_end(void* p) { ((Handle*) p)->tracing = false; }

const char* spcx_trace_json(void* p) {
    Handle* h = (Handle*) p;
    std::ostringstream s;
    s << "{\"dropped\":" << h->trace_dropped
      << ",\"context_resets\":" << h->context_resets << ",\"execution\":[";
    bool first = true;
    for (unsigned pc = 0; pc < h->execution.size(); ++pc) {
        const Execution& e = h->execution[pc];
        if (!e.count) continue;
        if (!first) s << ',';
        first = false;
        s << '[' << pc << ',' << e.count << ',' << e.first << ',' << e.last << ']';
    }
    s << "],\"sites\":[";
    first = true;
    for (const auto& pair : h->sites) {
        if (!first) s << ',';
        first = false;
        const Site& k = pair.first;
        const Observation& o = pair.second;
        s << '[' << std::get<0>(k) << ',' << std::get<1>(k) << ',' << std::get<2>(k)
          << ',' << std::get<3>(k) << ',' << std::get<4>(k) << ',' << o.count
          << ',' << o.first << ',' << o.last << ',' << o.max_gap << ",[";
        bool first_value = true;
        for (unsigned v = 0; v < 256; ++v) {
            if (!(o.values[v / 64] & (uint64_t(1) << (v % 64)))) continue;
            if (!first_value) s << ',';
            first_value = false;
            s << v;
        }
        s << "]]";
    }
    s << "]}";
    h->trace_json = s.str();
    return h->trace_json.c_str();
}

void spcx_init_rom(void* p, const uint8_t* rom) {
    ((Handle*) p)->spc.init_rom(rom);
}

void spcx_write_port(void* p, int time, int port, int value) {
    ((Handle*) p)->spc.write_port(time, port, value);
}

int spcx_read_port(void* p, int time, int port) {
    return ((Handle*) p)->spc.read_port(time, port);
}

int spcx_end_frame(void* p, int end_time) {
    Handle* h = (Handle*) p;
    h->spc.set_output(h->out, OUT_SAMPLES);
    h->spc.end_frame(end_time);
    const uint64_t end_clock = h->clock_base + (uint64_t) end_time;
    capture_ram_delta(h, end_clock);
    h->clock_base += (uint64_t) end_time;
    return h->spc.sample_count();
}

const short* spcx_samples(void* p) { return ((Handle*) p)->out; }

void spcx_save(void* p, uint8_t* out) {
    ((Handle*) p)->spc.save_spc(out);
}

void spcx_log_begin(void* p, long max_events) {
    Handle* h = (Handle*) p;
    h->events.clear();
    h->dropped = 0;
    h->max_events = max_events > 0 ? (size_t) max_events : MAX_LOG_EVENTS_DEFAULT;
    h->logging = true;
    uint8_t state[SNES_SPC::spc_file_size];
    h->spc.save_spc(state);
    h->last_ram.assign(state + 0x100, state + 0x10100);
}

void spcx_log_end(void* p) { ((Handle*) p)->logging = false; }

long spcx_log_count(void* p) {
    size_t count = 0;
    for (const Event& e : ((Handle*) p)->events) if (e.kind == 0) ++count;
    return (long) count;
}

void spcx_log_copy(void* p, uint8_t* out) {
    size_t index = 0;
    for (const Event& e : ((Handle*) p)->events) {
        if (e.kind != 0) continue;
        uint32_t c = (uint32_t) e.clock;
        out[index * 6 + 0] = (uint8_t) c;
        out[index * 6 + 1] = (uint8_t) (c >> 8);
        out[index * 6 + 2] = (uint8_t) (c >> 16);
        out[index * 6 + 3] = (uint8_t) (c >> 24);
        out[index * 6 + 4] = (uint8_t) e.address;
        out[index * 6 + 5] = e.value;
        ++index;
    }
}

long spcx_event_count(void* p) { return (long) ((Handle*) p)->events.size(); }
long spcx_event_dropped(void* p) { return (long) ((Handle*) p)->dropped; }

void spcx_event_copy(void* p, uint8_t* out) {
    const std::vector<Event>& events = ((Handle*) p)->events;
    for (size_t i = 0; i < events.size(); ++i) {
        const Event& e = events[i];
        uint8_t* record = out + i * 12;
        for (int b = 0; b < 8; ++b) record[b] = (uint8_t) (e.clock >> (b * 8));
        record[8] = (uint8_t) e.address;
        record[9] = (uint8_t) (e.address >> 8);
        record[10] = e.value;
        record[11] = e.kind;
    }
}

long spcx_exact_state(void* p, uint8_t* out, long capacity) {
    if (capacity < 0 || capacity > 1 << 20) return -1;
    unsigned char* cursor = out;
    ((Handle*) p)->spc.copy_state(&cursor, copy_state_bytes);
    long size = (long) (cursor - out);
    return size <= capacity ? size : -size;
}

}
