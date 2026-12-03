// Headless Verilator harness for the P2000T core (p2000t_sim.sv).
// Adapted from VG5000_MiSTer/verilator/sim_main.cpp (PNG writer, Z80 trace,
// PS/2 paste).
//
//   ./obj_dir/Vp2000t_sim --rom ../software/roms/p2000.rom --cart ../software/roms/basic.rom \
//        --frames 300 --png out.png --text-end
//   ./obj_dir/Vp2000t_sim --rom R --cart C --type 'PRINT 12*3\n@150' --frames 300 --text-end
//   ./obj_dir/Vp2000t_sim --rom R --cart C --tape game.cas --type 'CLOAD\n@150' --frames 3000
//
// Run with --help for every option.

#include "Vp2000t_sim.h"
#include "Vp2000t_sim__Dpi.h"
#include "svdpi.h"
#include "verilated.h"
#if VM_TRACE
#include "verilated_vcd_c.h"
#endif

#include <zlib.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>
#include <map>
#include <set>
#include <algorithm>
#include <sys/stat.h>

static const uint64_t CLK_HZ = 60000000;

static Vp2000t_sim* top;
static uint64_t cycles = 0;
#if VM_TRACE
static VerilatedVcdC* vcd = nullptr;
#endif
static int vcd_from = -1, vcd_to = -1;

// ---------------------------------------------------------------- options
static std::string tape_out_path;
static int uart_baud = 1200, rxd_low_from = -1;
static bool ser_split = false, uart_7e1 = false;
struct UartSend { int frame; std::string text; };
static std::vector<UartSend> uart_sends;
static std::vector<std::pair<uint64_t,int>> rxd_evs; static size_t rxd_i = 0;   // (cycle, level)
static void queue_uart(const std::string& t0) {
  std::string t; for (size_t i = 0; i < t0.size(); i++) {
    if (t0[i] == '\\' && i + 1 < t0.size()) { char n = t0[++i]; t += n == 'r' ? '\r' : n == 'n' ? '\n' : n == 'e' ? 27 : n == 'f' ? 12 : n; }
    else t += t0[i]; }
  uint64_t bitc = CLK_HZ / uart_baud, c = cycles + bitc;
  for (unsigned char ch : t) {
    int b = ch;
    if (uart_7e1) { b &= 0x7F; if (__builtin_popcount(b) & 1) b |= 0x80; }
    rxd_evs.push_back({c, 0}); c += bitc;
    for (int i = 0; i < 8; i++) { rxd_evs.push_back({c, (b >> i) & 1}); c += bitc; }
    rxd_evs.push_back({c, 1}); c += 2 * bitc;
  }
}
static std::string uart_rx;          // what the P2000 sent on TxD
static uint64_t uart_next = 0; static int uart_bit = -1; static int uart_byte = 0; static int uart_prev = 1;
static bool tape_wprot = false;
static int rewind_at = -1;
static std::string rom_path, cart_path, tape_path, outdir = "out", png_path, trace_path, stop_text, wav_path, ramdump_path;
static bool model_m = false; static std::string charrom_path;
// floppies: images served like hps_io (one 4 KB request per track)
static bool disk_en = false, fd_wprot = false, coboard_en = false;
static std::string fd_path[2];
static std::vector<uint8_t> fd_img[2];
static bool fd_dirty[2] = {false, false};
static int sd_st = 0, sd_drv = 0, sd_k = 0, sd_sub = 0; static bool sd_write = false; static uint32_t sd_lba0 = 0;
static long fd_reads = 0, fd_writes = 0;
static void fd_service() {
  if (sd_st == 0) {
    for (int i = 0; i < 2; i++) if (((top->fd_rd | top->fd_wr) >> i) & 1) {
      sd_drv = i; sd_write = (top->fd_wr >> i) & 1; sd_lba0 = top->fd_lba; sd_k = 0; sd_sub = 0;
      top->fd_ack = 1 << i; sd_st = 1; if (sd_write) fd_writes++; else fd_reads++; return;
    }
    return;
  }
  size_t base = (size_t)sd_lba0 * 512;
  std::vector<uint8_t>& im = fd_img[sd_drv];
  if (!sd_write) {
    if (sd_sub == 0) { top->fd_buff_addr = sd_k; top->fd_buff_dout = base + sd_k < im.size() ? im[base + sd_k] : 0; top->fd_buff_wr = 1; sd_sub = 1; }
    else { top->fd_buff_wr = 0; sd_sub = 0; if (++sd_k == 4096) { top->fd_ack = 0; sd_st = 0; } }
  } else {
    if (sd_sub == 0) { top->fd_buff_addr = sd_k; sd_sub = 1; }
    else if (sd_sub < 3) sd_sub++;
    else { if (base + sd_k < im.size()) im[base + sd_k] = top->fd_buff_din; fd_dirty[sd_drv] = true; sd_sub = 0;
           if (++sd_k == 4096) { top->fd_ack = 0; sd_st = 0; } }
  }
}
static int run_frames = 0, every = 0, trace_from = 0, trace_to = 1 << 30, mem_size = 0;
static std::set<int> shots, text_frames;
static bool text_at_end = false, io_log = false, tape_log = false, tape_turbo = false, pc_layout = true;
static bool type_lower = false;
static int tape_at = -1;
static int eject_at = -1, reset_at = -1;
static int until_base = -1;
static int stop_after_motor = -1, motor_off_frame = -1; static bool motor_was_on = false;
struct Peek { int frame; unsigned addr, n; };
static std::vector<Peek> peeks;

// ---------------------------------------------------------------- PNG
static void put32(std::vector<uint8_t>& v, uint32_t x) {
  v.push_back(x >> 24); v.push_back(x >> 16); v.push_back(x >> 8); v.push_back(x);
}
static void chunk(FILE* f, const char* type, const std::vector<uint8_t>& data) {
  std::vector<uint8_t> b; put32(b, data.size());
  b.insert(b.end(), type, type + 4); b.insert(b.end(), data.begin(), data.end());
  uint32_t crc = crc32(0, b.data() + 4, b.size() - 4);
  put32(b, crc); fwrite(b.data(), 1, b.size(), f);
}
static bool write_png(const std::string& path, int w, int h, const std::vector<uint8_t>& rgb) {
  FILE* f = fopen(path.c_str(), "wb"); if (!f) return false;
  static const uint8_t sig[8] = {137, 80, 78, 71, 13, 10, 26, 10}; fwrite(sig, 1, 8, f);
  std::vector<uint8_t> ihdr; put32(ihdr, w); put32(ihdr, h);
  ihdr.push_back(8); ihdr.push_back(2); ihdr.push_back(0); ihdr.push_back(0); ihdr.push_back(0);
  chunk(f, "IHDR", ihdr);
  std::vector<uint8_t> raw; raw.reserve((w * 3 + 1) * h);
  for (int y = 0; y < h; y++) { raw.push_back(0); raw.insert(raw.end(), &rgb[y * w * 3], &rgb[y * w * 3] + w * 3); }
  uLongf zl = compressBound(raw.size()); std::vector<uint8_t> z(zl);
  compress2(z.data(), &zl, raw.data(), raw.size(), 6); z.resize(zl);
  chunk(f, "IDAT", z); chunk(f, "IEND", {}); fclose(f); return true;
}

// ---------------------------------------------------------------- video capture
// The active picture (480 x 240 at ce_pix) is saved with each line doubled.
static const int FB_W = 800, FB_H = 320;
static std::vector<uint8_t> fb(FB_W * FB_H * 3);
static int vx = 0, vy = 0, max_x = 0, last_w = 0, last_h = 0;
static bool prev_hb = true, prev_vs = false, line_had_pixels = false;
static int frame = 0;

static void save_frame(const std::string& path) {
  if (last_w == 0) { last_w = std::min(max_x, FB_W); last_h = std::min(vy, FB_H); }
  std::vector<uint8_t> out(last_w * last_h * 2 * 3);
  for (int y = 0; y < last_h; y++) for (int k = 0; k < 2; k++)
    memcpy(&out[(y * 2 + k) * last_w * 3], &fb[y * FB_W * 3], last_w * 3);
  if (!write_png(path, last_w, last_h * 2, out)) fprintf(stderr, "cannot write %s\n", path.c_str());
  uint32_t c = crc32(0, out.data(), out.size());
  std::set<uint32_t> cols;
  for (size_t i = 0; i + 2 < out.size(); i += 3) { cols.insert(out[i] << 16 | out[i + 1] << 8 | out[i + 2]); if (cols.size() > 8) break; }
  printf("f%d shot %s %dx%d crc %08X colours %zu\n", frame, path.c_str(), last_w, last_h * 2, c, cols.size());
}

// ---------------------------------------------------------------- memory / screen
static uint8_t tape_rd(unsigned a) {
  static svScope sc = nullptr;
  if (!sc) { sc = svGetScopeFromName("TOP.p2000t_sim"); svSetScope(sc); }
  return (uint8_t)sim_tape_peek(a & 0xFFFF);
}
static uint8_t mem_rd(unsigned a) {
  static svScope sc = nullptr;
  if (!sc) { sc = svGetScopeFromName("TOP.p2000t_sim"); svSetScope(sc); }
  return (uint8_t)sim_peek(a & 0xFFFF);
}
// 24 rows of 80 bytes at 5000, the first 40 shown (scroll register ignored here)
static std::string screen_text() {
  std::string all;
  for (int y = 0; y < 24; y++) {
    std::string line;
    for (int x = 0; x < (model_m ? 80 : 40); x++) {
      uint8_t c = mem_rd(0x5000 + y * 80 + x) & 0x7F;
      line += (c >= 0x20 && c < 0x7F) ? char(c) : ' ';
    }
    while (!line.empty() && line.back() == ' ') line.pop_back();
    all += line + "\n";
  }
  return all;
}
static void print_text(int f) {
  printf("--- screen at frame %d (video RAM 5000) ---\n", f);
  std::string t = screen_text(); size_t p = 0;
  while (p < t.size()) { size_t q = t.find('\n', p); printf("|%s\n", t.substr(p, q - p).c_str()); p = q + 1; }
  fflush(stdout);
}

// ---------------------------------------------------------------- keyboard matrix (MAME KEY.0..KEY.9)
struct RC { int row, col; };
static const std::map<std::string, RC> named_keys = {
  {"left", {0, 0}}, {"up", {0, 2}}, {"tab", {1, 0}}, {"space", {2, 1}}, {"down", {2, 5}}, {"right", {2, 7}},
  {"shiftlock", {3, 0}}, {"code", {4, 0}}, {"clrln", {5, 0}}, {"bs", {5, 4}}, {"enter", {6, 4}}, {"ret", {6, 4}},
  {"shift", {9, 0}}, {"kp0", {2, 3}}, {"kp1", {7, 3}}, {"kp2", {7, 2}}, {"kp3", {7, 0}}, {"kp4", {8, 3}},
  {"kp5", {8, 2}}, {"kp6", {8, 0}}, {"kp7", {6, 3}}, {"kp8", {6, 2}}, {"kp9", {6, 0}}, {"kpcomma", {2, 0}},
  {"kp00", {2, 2}}, {"lr", {7, 4}}, {"quarter", {8, 4}},
};
// P2000T key caps (MAME PORT_CHAR): unshifted / shifted character per (row, col); \x01 = no character
static const char* KEYS_N[10] = {"\x01" "6\x01q357" "4", "\th" "zsdgjf", "\x01 \x01\x01#\x01,\x01", "\x01n<xcbmv",
                                 "\x01" "yawetur", "\x01" "9\x01\x01\x01" "01-", "\x01o\x01\x01\np8@",
                                 "\x01.\x01\x01\x01/k2", "\x01l\x01\x01\x01;i:", "\x01\x01\x01\x01\x01\x01\x01\x01"};
static const char* KEYS_S[10] = {"\x01&\x01Q\x01%'$", "\x01HZSDGJF", "\x01\x01\x01\x01\x01\x01\x01\x01", "\x01N>XCBMV",
                                 "\x01YAWETUR", "\x01)\x01\x01\x01=!\x01", "\x01O\x01\x01\x01P(^",
                                 "\x01\x01\x01\x01\x01?K\"", "\x01L\x01\x01\x01+I*", "\x01\x01\x01\x01\x01\x01\x01\x01"};
static bool char_key(char c, RC& rc, bool& shift) {
  for (int r = 0; r < 10; r++) for (int k = 0; k < 8; k++)
    if (KEYS_N[r][k] == c) { rc = {r, k}; shift = false; return true; }
  for (int r = 0; r < 10; r++) for (int k = 0; k < 8; k++)
    if (KEYS_S[r][k] == c) { rc = {r, k}; shift = true; return true; }
  return false;
}
struct KeyEv { int frame; RC rc; bool down; };
static std::vector<KeyEv> key_evs;
static std::map<int, int> key_count;
// The monitor scans the keyboard every 20 ms (one frame): hold each key 4 frames
static void schedule_text(int f, const std::string& t) {
  for (size_t i = 0; i < t.size(); i++) {
    char c = t[i];
    if (c == '\\' && i + 1 < t.size() && t[i + 1] == 'n') { c = '\n'; i++; }
    RC rc; bool shift;
    char lc = c;
    if (type_lower && c >= 'A' && c <= 'Z') lc = c - 'A' + 'a';
    if (!char_key(lc, rc, shift)) { fprintf(stderr, "cannot type '%c'\n", c); continue; }
    RC sh = named_keys.at("shift");
    // the monitor reads the Shift row after decoding the key (handle_key):
    // Shift goes down two frames before the key, as a typist does
    if (shift) { key_evs.push_back({f, sh, true}); f += 2; }
    key_evs.push_back({f, rc, true});
    key_evs.push_back({f + 4, rc, false});
    if (shift) key_evs.push_back({f + 5, sh, false});
    f += (c == '\n') ? 20 : 8;
  }
}

// --paste: PS/2 key events through rtl/p2000_keyboard.sv (PC layout)
struct Ps2Ev { uint64_t cycle; int code; bool down; };
static std::vector<Ps2Ev> ps2_evs; static size_t ps2_i = 0; static int ps2_toggle = 0;
struct PasteReq { int frame; std::string text; int hold_ms, gap_ms; };
static std::vector<PasteReq> paste_reqs;
static int ps2_code(char ch, bool& shift) {
  static const char* up = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
  static const int uc[] = {0x1C,0x32,0x21,0x23,0x24,0x2B,0x34,0x33,0x43,0x3B,0x42,0x4B,0x3A,0x31,0x44,0x4D,0x15,0x2D,0x1B,0x2C,0x3C,0x2A,0x1D,0x22,0x35,0x1A};
  shift = false;
  for (int i = 0; up[i]; i++) { if (up[i] == ch) { shift = true; return uc[i]; } if (up[i] + 32 == ch) return uc[i]; }
  switch (ch) {
    case '1': return 0x16; case '2': return 0x1E; case '3': return 0x26; case '4': return 0x25; case '5': return 0x2E;
    case '6': return 0x36; case '7': return 0x3D; case '8': return 0x3E; case '9': return 0x46; case '0': return 0x45;
    case ' ': return 0x29; case ',': return 0x41; case '.': return 0x49; case ';': return 0x4C; case '=': return 0x55;
    case '-': return 0x4E; case '/': return 0x4A; case '\n': return 0x5A; case '\'': return 0x52;
    case ':': shift = true; return 0x4C; case '*': shift = true; return 0x3E; case '(': shift = true; return 0x46;
    case ')': shift = true; return 0x45; case '"': shift = true; return 0x52; case '+': shift = true; return 0x55;
    case '$': shift = true; return 0x25; case '<': shift = true; return 0x41; case '>': shift = true; return 0x49;
    case '!': shift = true; return 0x16; case '@': shift = true; return 0x1E; case '#': shift = true; return 0x26;
    case '%': shift = true; return 0x2E; case '^': shift = true; return 0x36; case '&': shift = true; return 0x3D;
    case '?': shift = true; return 0x4A;
  }
  return -1;
}
static void expand_paste(const PasteReq& p, uint64_t base) {
  const uint64_t ms = CLK_HZ / 1000; uint64_t t = base;
  std::string txt; for (size_t i = 0; i < p.text.size(); i++) {
    if (p.text[i] == '\\' && i + 1 < p.text.size() && p.text[i + 1] == 'n') { txt += '\n'; i++; } else txt += p.text[i]; }
  for (char ch : txt) {
    if (ch == '{' || ch == '}' || ch == '|') {   // F1 / F2 / F3
      int c = ch == '{' ? 0x05 : ch == '}' ? 0x06 : 0x04;
      ps2_evs.push_back({t, c, true}); t += p.hold_ms * ms;
      ps2_evs.push_back({t, c, false}); t += p.gap_ms * ms; continue; }
    if (ch == '~') {                  // '~' = a Caps Lock tap (PC layout toggle)
      ps2_evs.push_back({t, 0x58, true}); t += p.hold_ms * ms;
      ps2_evs.push_back({t, 0x58, false}); t += p.gap_ms * ms; continue; }
    bool sh; int c = ps2_code(ch, sh); if (c < 0) continue;
    if (sh) { ps2_evs.push_back({t, 0x12, true}); t += 5 * ms; }
    ps2_evs.push_back({t, c, true}); t += p.hold_ms * ms;
    ps2_evs.push_back({t, c, false}); t += 2 * ms;
    if (sh) { ps2_evs.push_back({t, 0x12, false}); }
    t += p.gap_ms * ms; }
}

static void tick() {
  while (ps2_i < ps2_evs.size() && ps2_evs[ps2_i].cycle <= cycles) {
    const Ps2Ev& e = ps2_evs[ps2_i++]; ps2_toggle ^= 1;
    top->ps2_key = (e.code & 0x1FF) | (e.down << 9) | (ps2_toggle << 10); }
  while (rxd_i < rxd_evs.size() && rxd_evs[rxd_i].first <= cycles) top->ser_rxd = rxd_evs[rxd_i++].second;
  {   // serial TxD: 8N1 UART decoder sampling mid-bit
    int tx = top->reset ? 1 : top->ser_txd;
    uint64_t bitc = CLK_HZ / uart_baud;
    if (uart_bit < 0) { if (uart_prev && !tx) { uart_bit = 0; uart_next = cycles + bitc + bitc / 2; uart_byte = 0; } }
    else if (cycles >= uart_next) {
      if (uart_bit < 8) { uart_byte |= tx << uart_bit; uart_bit++; uart_next += bitc; }
      else { uart_rx += (char)uart_byte; uart_bit = -1; }
    }
    uart_prev = tx;
  }
  if (disk_en) fd_service();
  top->clk = 0; top->eval();
#if VM_TRACE
  if (vcd && frame >= vcd_from && frame <= vcd_to) vcd->dump(cycles * 2);
#endif
  top->clk = 1; top->eval();
#if VM_TRACE
  if (vcd && frame >= vcd_from && frame <= vcd_to) vcd->dump(cycles * 2 + 1);
#endif
  cycles++;
}

static std::vector<uint8_t> read_file(const std::string& p) {
  std::vector<uint8_t> d; FILE* f = fopen(p.c_str(), "rb");
  if (!f) { fprintf(stderr, "cannot open %s\n", p.c_str()); exit(3); }
  fseek(f, 0, SEEK_END); d.resize(ftell(f)); fseek(f, 0, SEEK_SET);
  if (fread(d.data(), 1, d.size(), f) != d.size()) { fprintf(stderr, "short read %s\n", p.c_str()); exit(3); }
  fclose(f); return d;
}
static void download(int index, const std::vector<uint8_t>& d) {
  top->dl_busy = 1; top->dl_index = index; tick(); tick();
  for (size_t i = 0; i < d.size(); i++) {
    top->dl_wr = 1; top->dl_index = index; top->dl_addr = i; top->dl_data = d[i];
    tick(); top->dl_wr = 0; tick();
  }
  top->dl_wr = 0; tick();
  top->dl_busy = 0; tick(); tick();
}

// ---------------------------------------------------------------- CPU trace (MAME debugger format)
//   mame p2000t -debug, then: trace sim.tr,maincpu,noloop,{tracelog "AF=%04X BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X SP=%04X ",af,bc,de,hl,ix,iy,sp}
static FILE* trace_f = nullptr;
static uint32_t reg_bits(int lo, int n) {
  uint32_t v = 0;
  for (int i = 0; i < n; i++) { int b = lo + i; if ((top->cpu_reg[b >> 5] >> (b & 31)) & 1) v |= 1u << i; }
  return v;
}
static bool prefix_pending = false;
static uint64_t trace_lines = 0;
static uint8_t last_fetch = 0;
static void trace_fetch(uint16_t pc, uint8_t op) {
  bool cont = prefix_pending;
  prefix_pending = !cont && (op == 0xCB || op == 0xDD || op == 0xED || op == 0xFD);
  if (op == 0xCB && cont) prefix_pending = false;
  if ((last_fetch == 0xDD || last_fetch == 0xFD) && op == 0xCB) prefix_pending = false;
  last_fetch = op;
  if (cont || !trace_f || frame < trace_from || frame > trace_to) return;
  uint32_t A = reg_bits(0, 8), F = reg_bits(8, 8), SP = reg_bits(48, 16);
  uint32_t BC = reg_bits(80, 16), DE = reg_bits(96, 16), HL = reg_bits(112, 16), IX = reg_bits(128, 16), IY = reg_bits(192, 16);
  if (getenv("TRACE_CYC")) fprintf(trace_f, "%llu ", (unsigned long long)cycles);
  fprintf(trace_f, "AF=%04X BC=%04X DE=%04X HL=%04X IX=%04X IY=%04X SP=%04X %04X: ; %02X\n",
          (A << 8) | F, BC, DE, HL, IX, IY, SP, pc, op);
  trace_lines++;
}

// ---------------------------------------------------------------- WAV (beeper)
static FILE* wav = nullptr; static uint32_t wav_samples = 0;
static void wav_close() {
  if (!wav) return;
  uint32_t rate = 44100, bytes = wav_samples * 2;
  fseek(wav, 0, SEEK_SET);
  auto w32 = [](uint32_t v) { fwrite(&v, 4, 1, wav); };
  auto w16 = [](uint16_t v) { fwrite(&v, 2, 1, wav); };
  fwrite("RIFF", 1, 4, wav); w32(36 + bytes); fwrite("WAVEfmt ", 1, 8, wav);
  w32(16); w16(1); w16(1); w32(rate); w32(rate * 2); w16(2); w16(16);
  fwrite("data", 1, 4, wav); w32(bytes); fclose(wav);
}

static void usage() {
  puts("Vp2000t_sim options:\n"
       "  --rom FILE              monitor ROM (p2000.rom, 4 KB) or monitor + cartridge (20 KB), required\n"
       "  --cart FILE             cartridge for 1000-4FFF (basic.rom, 16 KB)\n"
       "  --mem 16|32|40|80       RAM size in KB (default 16)\n"
       "  --tape FILE[@FRAME]     tape image (.cas), mounted at FRAME (default: before reset)\n"
       "  --eject FRAME           OSD Eject tape at FRAME\n"
       "  --reset-at FRAME        reset the machine at FRAME (OSD Apply and reset)\n"
       "  --turbo                 Tape speed = 6x\n"
       "  --tape-log              log motor changes with the tape position\n"
       "  --frames N              stop after N frames (required)\n"
       "  --png FILE              write the last frame to FILE (lines doubled)\n"
       "  --shots F1,F2,..        write OUTDIR/frame_NNNNN.png at these frames\n"
       "  --every K               a shot every K frames\n"
       "  --outdir DIR            (default ./out)\n"
       "  --type 'TEXT@FRAME'     type TEXT into the matrix from FRAME (\\n = RETURN), 8 frames per key\n"
       "  --lower                 --type sends capitals as unshifted (lower-case) keys\n"
       "  --paste 'TEXT@F[:HOLD:GAP]' type TEXT through rtl/p2000_keyboard.sv (PS/2, PC layout; ~ = Caps Lock, { } | = F1 F2 F3)\n"
       "  --positional            --paste uses the positional layout\n"
       "  --key NAME@FRAME[:N]    hold a key N frames (left up tab space down right shiftlock code\n"
       "                          clrln bs enter shift kp0..kp9 kpcomma kp00 lr quarter)\n"
       "  --text F1,F2,..         print the screen (video RAM 5000) at these frames\n"
       "  --text-end              print it at the end\n"
       "  --until 'TEXT'          stop when TEXT appears (more often than when typing ended; every 10 frames)\n"
       "  --stop-after-motor N    stop N frames after the tape motor last went off\n"
       "  --peek ADDR:N@FRAME     print N bytes of memory at FRAME\n"
       "  --ramdump FILE          write 64 KB at the end\n"
       "  --tape-out FILE         write the tape image (as recorded) at the end\n"
       "  --uart-baud N           decode the serial TxD at N baud (default 1200), print it at the end\n"
       "  --rxd-low FRAME         hold the serial RxD low (space) from FRAME\n"
       "  --uart-send 'TEXT@F'    send TEXT to RxD at --uart-baud from frame F (\\r \\n \\e \\f escapes)\n"
       "  --uart-7e1              --uart-send adds even parity in bit 7\n"
       "  --ser-split             the Viditel 1200/75 adapter on (TxD decoded at 75, re-sent at --uart-baud)\n"
       "  --wprot                 the tape is write protected\n"
       "  --rewind FRAME          OSD Rewind tape at FRAME\n"
       "  --trace FILE[:F1[:F2]]  Z80 trace in MAME tracelog format, frames F1..F2\n"
       "  --vcd FILE:F1:F2        VCD of frames F1..F2 (make vcd build)\n"
       "  --io-log                log I/O writes (frame, port, data)\n"
       "  --wav FILE              beeper as 44.1 kHz mono WAV\n"
       "  --model-m               P2000M (80-column video board)\n"
       "  --disk                  extension board on (CTC + floppy controller; forces 80 KB)\n"
       "  --fd1 FILE / --fd2 FILE drive 1 / 2 image (raw .dsk; implies --disk); written back to FILE.out\n"
       "  --fd-wprot              the floppies are write protected\n"
       "  --coboard               CP/M co-board (implies --disk)\n"
       "  --charrom FILE          P2000M character ROM (3 KB, boot2.rom)\n");
}
static std::pair<std::string, int> split_at(const std::string& s) {
  size_t p = s.rfind('@');
  if (p == std::string::npos) { fprintf(stderr, "missing @FRAME in '%s'\n", s.c_str()); exit(3); }
  return {s.substr(0, p), atoi(s.c_str() + p + 1)};
}
static void parse_list(const char* s, std::set<int>& out) {
  std::string t(s); size_t p = 0;
  while (p < t.size()) { size_t q = t.find(',', p); if (q == std::string::npos) q = t.size();
    out.insert(atoi(t.substr(p, q - p).c_str())); p = q + 1; }
}

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  std::string vcd_path;
  for (int i = 1; i < argc; i++) {
    std::string a = argv[i];
    auto next = [&]() -> const char* { if (i + 1 >= argc) { fprintf(stderr, "%s needs a value\n", a.c_str()); exit(3); } return argv[++i]; };
    if (a == "--help" || a == "-h") { usage(); return 0; }
    else if (a == "--rom") rom_path = next();
    else if (a == "--cart") cart_path = next();
    else if (a == "--mem") { int m = atoi(next()); mem_size = m >= 80 ? 3 : m >= 40 ? 2 : m >= 32 ? 1 : 0; }
    else if (a == "--tape") { std::string v = next(); size_t at = v.rfind('@');
      if (at != std::string::npos && at > v.rfind('/')) { tape_at = atoi(v.c_str() + at + 1); v = v.substr(0, at); } tape_path = v; }
    else if (a == "--eject") eject_at = atoi(next());
    else if (a == "--reset-at") reset_at = atoi(next());
    else if (a == "--turbo") tape_turbo = true;
    else if (a == "--tape-log") tape_log = true;
    else if (a == "--frames") run_frames = atoi(next());
    else if (a == "--png") png_path = next();
    else if (a == "--shots") parse_list(next(), shots);
    else if (a == "--every") every = atoi(next());
    else if (a == "--outdir") outdir = next();
    else if (a == "--type") { auto p = split_at(next()); schedule_text(p.second, p.first); }
    else if (a == "--lower") type_lower = true;
    else if (a == "--paste") {
      std::string v = next(); int hold = 60, gap = 60; size_t at = v.rfind('@');
      std::string tail = v.substr(at + 1); int f = atoi(tail.c_str());
      size_t c1 = tail.find(':'); if (c1 != std::string::npos) { hold = atoi(tail.c_str() + c1 + 1);
        size_t c2 = tail.find(':', c1 + 1); if (c2 != std::string::npos) gap = atoi(tail.c_str() + c2 + 1); }
      paste_reqs.push_back({f, v.substr(0, at), hold, gap}); }
    else if (a == "--positional") pc_layout = false;
    else if (a == "--key") {
      std::string s = next(); int len = 4; size_t c = s.find(':');
      if (c != std::string::npos) { len = atoi(s.c_str() + c + 1); s = s.substr(0, c); }
      auto p = split_at(s); auto it = named_keys.find(p.first);
      if (it == named_keys.end()) { fprintf(stderr, "unknown key %s\n", p.first.c_str()); return 3; }
      key_evs.push_back({p.second, it->second, true});
      key_evs.push_back({p.second + len, it->second, false});
    }
    else if (a == "--text") parse_list(next(), text_frames);
    else if (a == "--text-end") text_at_end = true;
    else if (a == "--until") stop_text = next();
    else if (a == "--stop-after-motor") stop_after_motor = atoi(next());
    else if (a == "--peek") { auto p = split_at(next()); unsigned ad = 0, n = 16; sscanf(p.first.c_str(), "%x:%u", &ad, &n); peeks.push_back({p.second, ad, n}); }
    else if (a == "--ramdump") ramdump_path = next();
    else if (a == "--tape-out") tape_out_path = next();
    else if (a == "--uart-baud") uart_baud = atoi(next());
    else if (a == "--rxd-low") rxd_low_from = atoi(next());
    else if (a == "--uart-7e1") uart_7e1 = true;
    else if (a == "--ser-split") ser_split = true;
    else if (a == "--uart-send") { std::string v = next(); size_t at = v.rfind('@');
      uart_sends.push_back({atoi(v.c_str() + at + 1), v.substr(0, at)}); }
    else if (a == "--wprot") tape_wprot = true;
    else if (a == "--rewind") rewind_at = atoi(next());
    else if (a == "--trace") {
      std::string s = next(); size_t c = s.find(':');
      if (c != std::string::npos) {
        std::string r = s.substr(c + 1); s = s.substr(0, c);
        size_t d = r.find(':'); trace_from = atoi(r.c_str());
        if (d != std::string::npos) trace_to = atoi(r.c_str() + d + 1);
      }
      trace_path = s;
    }
    else if (a == "--vcd") { std::string s = next(); size_t c = s.find(':');
      vcd_path = s.substr(0, c); if (c != std::string::npos) sscanf(s.c_str() + c + 1, "%d:%d", &vcd_from, &vcd_to); }
    else if (a == "--io-log") io_log = true;
    else if (a == "--wav") wav_path = next();
    else if (a == "--model-m") model_m = true;
    else if (a == "--disk") disk_en = true;
    else if (a == "--coboard") { coboard_en = true; disk_en = true; }
    else if (a == "--fd1") { fd_path[0] = next(); disk_en = true; }
    else if (a == "--fd2") { fd_path[1] = next(); disk_en = true; }
    else if (a == "--fd-wprot") fd_wprot = true;
    else if (a == "--charrom") charrom_path = next();
    else { fprintf(stderr, "unknown option %s\n", a.c_str()); usage(); return 3; }
  }
  if (run_frames <= 0) { fprintf(stderr, "--frames N is required\n"); return 3; }
  if (rom_path.empty()) { fprintf(stderr, "--rom FILE is required\n"); return 3; }
  for (size_t p = 1; p <= outdir.size(); p++)
    if (p == outdir.size() || outdir[p] == '/') mkdir(outdir.substr(0, p).c_str(), 0755);
  std::stable_sort(key_evs.begin(), key_evs.end(), [](const KeyEv& x, const KeyEv& y) { return x.frame < y.frame; });

  top = new Vp2000t_sim;
#if VM_TRACE
  if (!vcd_path.empty()) { Verilated::traceEverOn(true); vcd = new VerilatedVcdC; top->trace(vcd, 99); vcd->open(vcd_path.c_str()); }
#else
  if (!vcd_path.empty()) { fprintf(stderr, "--vcd needs the trace build (make vcd)\n"); return 3; }
#endif
  top->reset = 1; top->use_ps2 = !paste_reqs.empty(); top->pc_layout = pc_layout; top->ps2_key = 0;
  if (disk_en) mem_size = 3;
  top->mem_size = mem_size; top->model_m = model_m; top->disk_en = disk_en; top->coboard_en = coboard_en; top->fd_wprot = fd_wprot;
  top->fd_ack = 0; top->fd_buff_wr = 0; top->fd_mounted = 0; top->tape_rewind = 0; top->tape_eject = 0; top->tape_turbo = tape_turbo; top->tape_wprot = tape_wprot; top->ser_rxd = 1; top->ser_split = ser_split; top->ser_baud = uart_baud;
  for (int i = 0; i < 3; i++) top->key_matrix[i] = 0;
  for (int i = 0; i < 16; i++) tick();
  std::vector<uint8_t> rom = read_file(rom_path);
  if (rom.size() > 20480) rom.resize(20480);
  download(0, rom);
  printf("rom: %s, %zu bytes\n", rom_path.c_str(), rom.size());
  if (!cart_path.empty()) {
    std::vector<uint8_t> c = read_file(cart_path);
    if (c.size() > 16384) c.resize(16384);
    download(2, c);
    printf("cartridge: %s, %zu bytes\n", cart_path.c_str(), c.size());
  }
  for (int i = 0; i < 2; i++) if (!fd_path[i].empty()) {
    fd_img[i] = read_file(fd_path[i]);
    top->fd_size = fd_img[i].size(); top->fd_readonly = 0; top->fd_mounted = 1 << i; tick(); top->fd_mounted = 0; tick();
    printf("drive %d: %s, %zu bytes\n", i + 1, fd_path[i].c_str(), fd_img[i].size());
  }
  if (!charrom_path.empty()) { std::vector<uint8_t> c = read_file(charrom_path); if (c.size() > 4096) c.resize(4096); download(3, c); }
  auto mount = [&]() {
    std::vector<uint8_t> t = read_file(tape_path);
    download(1, t);
    for (int i = 0; i < 300000 && !top->tape_loaded && !top->tape_bad; i++) tick();   // checksum pass
    printf("f%d tape: %s, %zu bytes, %s, %u cells\n", frame, tape_path.c_str(), t.size(),
           top->tape_loaded ? "ok" : "BAD IMAGE", (unsigned)top->tape_len);
  };
  if (!tape_path.empty() && tape_at < 0) mount();
  for (int i = 0; i < 64; i++) tick();
  top->reset = 0;

  if (!trace_path.empty()) { trace_f = fopen(trace_path.c_str(), "w"); if (!trace_f) { perror("trace"); return 3; } }
  if (!wav_path.empty()) { wav = fopen(wav_path.c_str(), "wb"); uint8_t h[44] = {0}; fwrite(h, 1, 44, wav); }

  size_t ki = 0;
  uint64_t wav_acc = 0;
  bool prev_io = false, prev_fetch = false, prev_rfsh = false, fetch_done = false;
  uint16_t fetch_pc = 0; uint8_t fetch_byte = 0;
  int exit_code = 0, prev_motor = 0;

  while (frame < run_frames) {
    tick();

    bool fetch = !top->cpu_m1_n && !top->cpu_mreq_n && top->cpu_iorq_n && !top->cpu_rd_n;
    if (fetch && !prev_fetch) fetch_pc = top->cpu_a;
    if (fetch) fetch_byte = top->cpu_di;
    if (!fetch && prev_fetch) fetch_done = true;
    bool rfsh = !top->cpu_rfsh_n;
    if (fetch_done && prev_rfsh && !rfsh) { trace_fetch(fetch_pc, fetch_byte); fetch_done = false; }
    prev_rfsh = rfsh; prev_fetch = fetch;

    if (top->ce_pix) {
      bool hb = top->HBlank, vb = top->VBlank;
      if (!hb && !vb) {
        if (vx < FB_W && vy < FB_H) {
          uint8_t* p = &fb[(vy * FB_W + vx) * 3]; p[0] = top->R ? 255 : 0; p[1] = top->G ? 255 : 0; p[2] = top->B ? 255 : 0;
        }
        vx++; line_had_pixels = true;
      }
      if (hb && !prev_hb) {
        if (line_had_pixels) { max_x = std::max(max_x, vx); vy++; }
        vx = 0; line_had_pixels = false;
      }
      prev_hb = hb;
    }

    bool io = !top->cpu_iorq_n && top->cpu_m1_n && !top->cpu_wr_n;
    if (io_log && io && !prev_io) printf("f%d io W %02X <- %02X\n", frame, top->cpu_a & 0xFF, top->cpu_do);
    prev_io = io;
    {   // reads of the FDC (8C/8D) and CTC, with the data the CPU took
      static bool prev_rd = false; static uint8_t rd_port = 0, rd_data = 0;
      bool rd = !top->cpu_iorq_n && top->cpu_m1_n && !top->cpu_rd_n;
      if (rd) { rd_port = top->cpu_a & 0xFF; rd_data = top->cpu_di; }
      if (io_log && !rd && prev_rd && rd_port >= 0x88 && rd_port <= 0x8D) printf("f%d io R %02X -> %02X\n", frame, rd_port, rd_data);
      prev_rd = rd;
    }

    if (wav) { wav_acc += 44100; if (wav_acc >= CLK_HZ) { wav_acc -= CLK_HZ;
      int16_t s = top->beeper ? 8000 : -8000; fwrite(&s, 2, 1, wav); wav_samples++; } }

    int motor = (top->tape_fwd ? 1 : 0) | (top->tape_rev ? 2 : 0);
    if (tape_log && motor != prev_motor) {
      unsigned el = top->tape_elapsed;
      printf("f%d motor %s%s at cell %u of %u, elapsed %x:%02x, bar %u\n", frame, motor & 1 ? "FWD" : motor & 2 ? "REV" : "OFF",
             top->turbo_active ? " (turbo)" : "", (unsigned)top->tape_pos, (unsigned)top->tape_len, el >> 8, el & 0xFF, (unsigned)top->tape_fill);
      fflush(stdout);
    }
    prev_motor = motor;
    if (top->tape_rec) { printf("f%d recorded block %u\n", frame, (unsigned)top->tape_rec_blk); fflush(stdout); }

    bool vs = top->VSync;
    if (vs && !prev_vs) {
      if (vy > 0) { last_w = std::min(max_x, FB_W); last_h = std::min(vy, FB_H); }
      vy = 0; vx = 0; max_x = 0;
      frame++;
      if (shots.count(frame) || (every && frame % every == 0)) {
        char name[64]; snprintf(name, sizeof name, "/frame_%05d.png", frame);
        save_frame(outdir + name);
      }
      if (text_frames.count(frame)) print_text(frame);
      for (auto& pk : peeks) if (pk.frame == frame) {
        printf("f%d mem %04X:", frame, pk.addr);
        for (unsigned i = 0; i < pk.n; i++) printf(" %02X", mem_rd(pk.addr + i));
        printf("\n");
      }
      if (!tape_path.empty() && tape_at == frame) mount();
      if (rxd_low_from == frame) top->ser_rxd = 0;
      for (auto& u : uart_sends) if (u.frame == frame) queue_uart(u.text);
      if (rewind_at == frame) {
        top->tape_rewind = 1; for (int i = 0; i < 16; i++) tick(); top->tape_rewind = 0;
        printf("f%d tape rewound\n", frame);
      }
      if (eject_at == frame) {
        top->tape_eject = 1; for (int i = 0; i < 16; i++) tick(); top->tape_eject = 0;
        printf("f%d tape ejected (loaded %d)\n", frame, top->tape_loaded);
      }
      if (reset_at == frame) {
        top->reset = 1; for (int i = 0; i < 64; i++) tick(); top->reset = 0;
        printf("f%d reset\n", frame);
      }
      for (auto& p : paste_reqs) if (p.frame == frame) {
        expand_paste(p, cycles);
        std::sort(ps2_evs.begin() + ps2_i, ps2_evs.end(), [](const Ps2Ev& a, const Ps2Ev& b) { return a.cycle < b.cycle; }); }
      while (ki < key_evs.size() && key_evs[ki].frame <= frame) {
        KeyEv& e = key_evs[ki++]; int bit = e.rc.row * 8 + e.rc.col;
        key_count[bit] += e.down ? 1 : -1;
        if (key_count[bit] > 0) top->key_matrix[bit >> 5] |= 1u << (bit & 31);
        else top->key_matrix[bit >> 5] &= ~(1u << (bit & 31));
      }

      if (!stop_text.empty() && frame % 10 == 0) {
        std::string scr = screen_text(); int cnt = 0;
        for (size_t p = scr.find(stop_text); p != std::string::npos; p = scr.find(stop_text, p + 1)) cnt++;
        bool typing = ki < key_evs.size() || ps2_i < ps2_evs.size() || (!paste_reqs.empty() && frame <= paste_reqs.back().frame);
        if (typing || until_base < 0) until_base = cnt;
        else if (cnt > until_base) {
          printf("f%d found \"%s\" on screen\n", frame, stop_text.c_str()); stop_text.clear(); break;
        }
      }
      if (motor) { motor_was_on = true; motor_off_frame = -1; }
      else if (motor_was_on && motor_off_frame < 0) motor_off_frame = frame;
      if (stop_after_motor >= 0 && motor_off_frame >= 0 && frame - motor_off_frame >= stop_after_motor) {
        printf("f%d stop: motor off since f%d\n", frame, motor_off_frame); break;
      }
      if (frame % 500 == 0) fprintf(stderr, "frame %d\n", frame);
    }
    prev_vs = vs;
  }
  if (!stop_text.empty()) { printf("\"%s\" not found\n", stop_text.c_str()); exit_code = 2; }

  if (!png_path.empty()) save_frame(png_path);
  if (text_at_end) print_text(frame);
  if (!uart_rx.empty()) {
    printf("uart tx:");
    for (unsigned char c : uart_rx) { if (c >= 32 && c < 127) printf("%c", c); else printf("<%02X>", c); }
    printf("\n");
  }
  if (!tape_out_path.empty()) {
    FILE* f = fopen(tape_out_path.c_str(), "wb");
    svScope sc = svGetScopeFromName("TOP.p2000t_sim"); svSetScope(sc);
    unsigned n = (unsigned)sim_tape_cap() * 1280;
    if (f) { for (unsigned a = 0; a < n; a++) fputc(tape_rd(a), f); fclose(f); }
    printf("tape out: %s, %u bytes, %d blocks recorded\n", tape_out_path.c_str(), n, sim_tape_nblk());
  }
  if (!ramdump_path.empty()) {
    FILE* f = fopen(ramdump_path.c_str(), "wb");
    if (f) { for (unsigned a = 0; a < 0x10000; a++) fputc(mem_rd(a), f); fclose(f); }
  }
  if (trace_f) { fclose(trace_f); printf("trace: %llu instructions -> %s\n", (unsigned long long)trace_lines, trace_path.c_str()); }
#if VM_TRACE
  if (vcd) { vcd->close(); }
#endif
  for (int i = 0; i < 2; i++) if (fd_dirty[i]) {
    std::string o = fd_path[i] + ".out"; FILE* f = fopen(o.c_str(), "wb");
    if (f) { fwrite(fd_img[i].data(), 1, fd_img[i].size(), f); fclose(f); printf("drive %d written to %s\n", i + 1, o.c_str()); }
  }
  if (disk_en) printf("floppy: %ld track reads, %ld track writes\n", fd_reads, fd_writes);
  printf("done: %d frames, %llu cycles, last frame %dx%d\n", frame, (unsigned long long)cycles, last_w, last_h);
  wav_close();
  delete top;
  return exit_code;
}
