//============================================================================
//
//  Philips P2000T for MiSTer.
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  Machine: rtl/p2000t.sv (Z80 t80sv, ROM, RAM, I/O), video rtl/p2000_video.sv
//  + rtl/saa5050.sv, cassette rtl/p2000_mdcr.sv, keyboard rtl/p2000_keyboard.sv.
//
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

///////// Default values for ports not used in this core /////////

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign {SDRAM_DQ, SDRAM_A, SDRAM_BA, SDRAM_CLK, SDRAM_CKE, SDRAM_DQML, SDRAM_DQMH, SDRAM_nWE, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nCS} = 'Z;

assign VGA_F1 = 0;
assign VGA_SCALER = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

assign AUDIO_S = 1;
assign AUDIO_MIX = 0;

assign LED_POWER = 0;
assign LED_DISK = 0;
assign BUTTONS = 0;

//////////////////////////////////////////////////////////////////
// OSD (osd-standard.md, video-standard.md, tape-standard.md)
//
// status bits: 0 reset, [3:2] Memory (0 = 32 KB, 1 = 16 KB, 2 = 40, 3 = 80), [4] Tape speed, [6] Rewind tape (button),
// [7] Eject tape (button),
// [9:8] Aspect ratio, [11:10] Scale, [14:12] Scandoubler Fx, [15] Tape overlay,
// [16] Keyboard layout, [18] Tape audio, [19] Write protect tape, [20] Joysticks,
// [21] Serial (Viditel 1200/75 adapter).
// Machine settings (Memory) wait for Apply and reset; video, input and tape
// rows act at once.
//
// ROMs: boot0.rom (or boot.rom) = monitor, 4 KB (or monitor + cartridge,
// 20 KB); boot1.rom = the cartridge in slot 1 (BASIC), 16 KB. Load ROM takes
// either form; Cartridge loads slot 1 alone. Both reset the machine.

`include "build_id.v"
localparam CONF_STR = {
	"P2000T;UART1200:9600:4800:2400:300;",
	"-;",
	"S0,CAS,Tape;",
	"H1S1,DSK,Drive 1;",
	"H1S2,DSK,Drive 2;",
	"F2,BINROM,Cartridge;",
	"F0,ROMBIN,Load ROM;",
	"-;",
	"O[22],Model,P2000T,P2000M;",
	"h1O[3:2],Memory,32 KB,16 KB,40 KB,80 KB;",
	"H1-,Memory: 80 KB (disk drives);",
	"O[25],Disk drives,Off,On;",
	"H1O[27],CP/M co-board,Off,On;",
	"-;",
	"P1,Machine;",
	"P2,Video;",
	"P3,Input;",
	"P4,Audio;",
	"-;",
	"h0-,Changes pending;",
	"R[0],Apply and reset;",

	"P1O[4],Tape speed,6x,Normal;",
	"P1-;",
	"P1O[19],Write protect tape,Off,On;",
	"P1O[21],Serial,Direct,Viditel 1200/75;",
	"H1P1O[26],Write protect disks,Off,On;",
	"P1-;",
	"P1T[6],Rewind tape;",
	"P1T[7],Eject tape;",

	"P2O[9:8],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"P2O[11:10],Scale,Normal,V-Integer,Narrower HV-Integer,Wider HV-Integer;",
	"P2O[14:12],Scandoubler Fx,None,HQ2x,CRT 25%,CRT 50%,CRT 75%;",
	"P2O[24:23],P2000M monitor,Green,Amber,White;",
	"P2-;",
	"P2O[15],Tape overlay,On,Off;",

	"P3O[16],Keyboard,PC (US),Positional;",
	"P3O[20],Joysticks,1 Arrows 2 Keypad,1 Keypad 2 Arrows;",

	"P4O[18],Tape audio,Off,On;",

	"I,Tape ready (rewound),Tape format not supported,Tape ejected,Blank tape ready (rewound);",
	"J1,Fire;",
	"jn,A;",
	"v,0;",
	"V,v",`BUILD_DATE
};

///////////////////////   CLOCKS   ///////////////////////////////

wire clk_sys;      // 60 MHz: CPU 2.5 MHz = /24, pixel 12 MHz = /5
assign DDRAM_CLK = clk_sys;            // the RAM disk (rtl/p2000_ramdisk.sv)
assign DDRAM_BURSTCNT = 8'd1;
wire pll_locked;

pll pll
(
	.refclk  (CLK_50M   ),
	.rst     (0         ),
	.outclk_0(clk_sys   ),
	.outclk_1(          ),
	.outclk_2(          ),
	.locked  (pll_locked)
);

///////////////////////   HPS   //////////////////////////////////

wire         forced_scandoubler;
wire   [1:0] buttons;
wire [127:0] status;
wire  [21:0] gamma_bus;
wire  [10:0] ps2_key;
wire  [31:0] joy0, joy1;
wire   [7:0] uart_mode;
wire  [31:0] uart_speed;

// SD slots: 0 tape (512-byte blocks), 1-2 floppy drives (4 KB tracks)
wire   [2:0] img_mounted, sd_rd, sd_wr, sd_ack;
wire         img_readonly, sd_buff_wr;
wire  [63:0] img_size;
wire  [31:0] sd_lba, fd_lba;
wire  [13:0] sd_buff_addr;
wire   [7:0] sd_buff_dout, sd_buff_din, fd_buff_din;
wire   [1:0] fd_rd, fd_wr;
wire         fd_busy;

wire         ioctl_download;
wire  [15:0] ioctl_index;
wire         ioctl_wr;
wire  [26:0] ioctl_addr;
wire   [7:0] ioctl_dout;

// settings the machine runs with, taken from the OSD at every reset
reg  [127:0] cfg = 128'd0;
wire         pending = status[3:2] != cfg[3:2] || status[22] != cfg[22] || status[25] != cfg[25] || status[27] != cfg[27];
wire         disk_en = cfg[25];
wire         coboard_en = disk_en & cfg[27];
wire         model_m = cfg[22];

reg          info_req = 0;
reg    [7:0] info = 8'd1;

hps_io #(.CONF_STR(CONF_STR), .VDNUM(3)) hps_io
(
	.clk_sys           (clk_sys           ),
	.HPS_BUS           (HPS_BUS           ),
	.EXT_BUS           (                  ),
	.gamma_bus         (gamma_bus         ),
	.forced_scandoubler(forced_scandoubler),
	.buttons           (buttons           ),
	.status            (status            ),
	.status_menumask   ({ 14'd0, !disk_en, pending } ),
	.info_req          (info_req          ),
	.info              (info              ),
	.ps2_key           (ps2_key           ),
	.ps2_kbd_led_use   ({2'b00, pc_layout}),     // Caps LED: the PC layout Caps Lock
	.ps2_kbd_led_status({2'b00, caps_led} ),
	.uart_mode         (uart_mode         ),
	.uart_speed        (uart_speed        ),
	.joystick_0        (joy0              ),
	.joystick_1        (joy1              ),

	.img_mounted       (img_mounted       ),
	.img_readonly      (img_readonly      ),
	.img_size          (img_size          ),
	.sd_lba            ('{sd_lba, fd_lba, fd_lba}),
	.sd_blk_cnt        ('{6'd0, 6'd7, 6'd7}),
	.sd_rd             ({fd_rd, sd_rd[0]} ),
	.sd_wr             ({fd_wr, sd_wr[0]} ),
	.sd_ack            (sd_ack            ),
	.sd_buff_addr      (sd_buff_addr      ),
	.sd_buff_dout      (sd_buff_dout      ),
	.sd_buff_din       ('{sd_buff_din, fd_buff_din, fd_buff_din}),
	.sd_buff_wr        (sd_buff_wr        ),

	.ioctl_download    (ioctl_download    ),
	.ioctl_index       (ioctl_index       ),
	.ioctl_wr          (ioctl_wr          ),
	.ioctl_addr        (ioctl_addr        ),
	.ioctl_dout        (ioctl_dout        ),
	.ioctl_wait        (1'b0              )
);

// index 0 (boot0.rom / boot.rom / Load ROM): monitor [+ cartridge];
// 0x40 (boot1.rom) and 2 (Cartridge): slot 1; 0x80 (boot2.rom): the
// P2000M character ROM (3 KB). The tape is slot S0
// (rtl/p2000_tape_sd.sv): loaded into the MDCR (tape_dl), recordings
// written back.
wire rom_dl  = ioctl_download && ioctl_index[7:0] == 8'h00;
wire cart_dl = ioctl_download && (ioctl_index[7:0] == 8'h40 || ioctl_index[7:0] == 8'h02);
wire crom_dl = ioctl_download && ioctl_index[7:0] == 8'h80;
wire tape_dl;

reg [15:0] cart_end = 16'h1000;
always @(posedge clk_sys) if (ioctl_wr) begin
	if (rom_dl && ioctl_addr >= 27'h1000 && ioctl_addr < 27'h5000) cart_end <= ioctl_addr[15:0] + 16'd1;
	if (cart_dl && ioctl_addr < 27'h4000) cart_end <= ioctl_addr[15:0] + 16'h1001;
end

///////////////////////   RESET   ////////////////////////////////

wire reset_req = !pll_locked || RESET || status[0] || buttons[1] || rom_dl || cart_dl;
always @(posedge clk_sys) if(reset_req) cfg <= status;

reg reset = 1'b1;
always @(posedge clk_sys) reset <= reset_req;

///////////////////////   CLOCK ENABLES   ////////////////////////

wire ce_cpu_p, ce_cpu_n, ce_pix, turbo_active, turbo_req;
p2000_clocks clocks
(
	.clk      (clk_sys     ),
	.turbo_req(turbo_req   ),
	.ce_cpu_p (ce_cpu_p    ),
	.ce_cpu_n (ce_cpu_n    ),
	.ce_pix   (ce_pix      ),
	.turbo    (turbo_active)
);

///////////////////////   TAPE (MDCR)   //////////////////////////
// The .cas image is held in block RAM (64 KB = 51 blocks; the largest of the
// 394 p2000t/software tapes is 43 blocks). Every mount starts rewound.
// Recording (CSAVE) writes into the image; rtl/p2000_tape_sd.sv writes the
// changed blocks back to the file when the motor stops. A blank tape is a
// .cas of zero blocks (releases/Blank tape.cas: 42 blocks, one side).
// Turbo: CPU and tape 6x while the motor runs (tape-standard rule 6), Tape
// speed read at each motor start.

wire cas_fwd, cas_rev, cas_wda, cas_wdc, cas_cip, cas_bet, cas_rdc, cas_rda, cas_wen;
wire tape_loaded, tape_bad, tape_moving, tape_sec, tape_sec_back, tape_total_ok, tape_blank;
wire tape_dl_wr, tape_rec, tape_ro, tape_unmount;
wire [24:0] tape_dl_addr;
wire  [7:0] tape_dl_data, tape_h_q;
wire [15:0] tape_h_addr;
wire  [6:0] tape_rec_blk;

p2000_tape_sd tape_sd
(
	.clk         (clk_sys      ),
	.img_mounted (img_mounted[0]),
	.img_readonly(img_readonly ),
	.img_size    (img_size     ),
	.sd_lba      (sd_lba       ),
	.sd_rd       (sd_rd[0]     ),
	.sd_wr       (sd_wr[0]     ),
	.sd_ack      (sd_ack[0]    ),
	.sd_buff_addr(sd_buff_addr[8:0]),
	.sd_buff_dout(sd_buff_dout ),
	.sd_buff_din (sd_buff_din  ),
	.sd_buff_wr  (sd_buff_wr   ),
	.dl          (tape_dl      ),
	.dl_wr       (tape_dl_wr   ),
	.dl_addr     (tape_dl_addr ),
	.dl_data     (tape_dl_data ),
	.h_addr      (tape_h_addr  ),
	.h_q         (tape_h_q     ),
	.rec_done    (tape_rec     ),
	.rec_blk     (tape_rec_blk ),
	.moving      (tape_moving  ),
	.readonly    (tape_ro      ),
	.unmount     (tape_unmount )
);
wire [24:0] tape_pos, tape_len;
wire [15:0] tape_total;

reg tape_dl_d = 0;
always @(posedge clk_sys) tape_dl_d <= tape_dl;

p2000_mdcr mdcr
(
	.clk       (clk_sys          ),
	.reset     (status[6]        ),
	.eject     (status[7] || tape_unmount),
	.dl        (tape_dl          ),
	.dl_wr     (tape_dl_wr       ),
	.dl_addr   (tape_dl_addr     ),
	.dl_data   (tape_dl_data     ),
	.fwd       (cas_fwd          ),
	.rev       (cas_rev          ),
	.wcd       (cas_wdc          ),
	.wda       (cas_wda          ),
	.wprot     (status[19] || tape_ro),
	.turbo_osd (!status[4]       ),
	.turbo_req (turbo_req        ),
	.cip       (cas_cip          ),
	.bet       (cas_bet          ),
	.rdc       (cas_rdc          ),
	.rda       (cas_rda          ),
	.wen       (cas_wen          ),
	.h_addr    (tape_h_addr      ),
	.h_q       (tape_h_q         ),
	.rec_done  (tape_rec         ),
	.rec_blk   (tape_rec_blk     ),
	.blank     (tape_blank       ),
	.loaded    (tape_loaded      ),
	.bad_image (tape_bad         ),
	.moving    (tape_moving      ),
	.sec_tick  (tape_sec         ),
	.sec_back  (tape_sec_back    ),
	.position  (tape_pos         ),
	.length    (tape_len         ),
	.total_sec (tape_total       ),
	.total_ok  (tape_total_ok    )
);

// OSD info after a mount: 1 = ready (rewound), 2 = not a .cas image;
// 3 after Eject tape. Main shows no info while the OSD menu is open, and
// Eject tape is pressed in the menu: that message waits until the menu has
// been closed for 0.5 s.
reg info_wait = 0, eject_q = 0, eject_info = 0;
reg [1:0] osd_s = 0;
reg [24:0] osd_closed = 0;
always @(posedge clk_sys) begin
	info_req <= 0;
	eject_q <= status[7];
	osd_s <= {osd_s[0], OSD_STATUS};
	if (osd_s[1]) osd_closed <= 0;
	else if (osd_closed != 25'd30000000) osd_closed <= osd_closed + 1'd1;
	if (status[7] && !eject_q) begin info_wait <= 0; eject_info <= 1; end
	else if (eject_info && osd_closed == 25'd30000000) begin eject_info <= 0; info <= 8'd3; info_req <= 1; end
	else if (tape_dl_d && !tape_dl) begin info_wait <= 1; eject_info <= 0; end
	else if (info_wait && (tape_loaded || tape_bad)) begin
		info_wait <= 0;
		info <= !tape_loaded ? 8'd2 : tape_blank ? 8'd4 : 8'd1;
		info_req <= 1;
	end
end

///////////////////////   MACHINE   //////////////////////////////

wire [79:0] kbd_matrix;
wire        pc_layout = !status[16];
wire        caps_led;
p2000_keyboard #(.CLK_HZ(60000000)) keyboard
(
	.clk      (clk_sys     ),
	.reset    (reset       ),
	.pc_layout(pc_layout   ),
	.ps2_key  (ps2_key     ),
	.matrix   (kbd_matrix  ),
	.caps     (caps_led    )
);

// Joysticks as the MW9 joystick module (Sanecal) and ifilot's joystick
// cartridge: they press keys. Stick 1 = the arrow keys + Space, stick 2 =
// keypad 8 2 4 6 + keypad 0 (Joysticks option swaps them). MiSTer joystick
// bits: 0 right, 1 left, 2 down, 3 up, 4 fire.
wire [31:0] joy_a = status[20] ? joy1 : joy0;   // arrows
wire [31:0] joy_k = status[20] ? joy0 : joy1;   // keypad
reg  [79:0] joy_matrix;
always @(posedge clk_sys) begin
	joy_matrix <= 80'd0;
	joy_matrix[ 0] <= joy_a[1];   // Left    P(0,0)
	joy_matrix[ 2] <= joy_a[3];   // Up      P(0,2)
	joy_matrix[21] <= joy_a[2];   // Down    P(2,5)
	joy_matrix[23] <= joy_a[0];   // Right   P(2,7)
	joy_matrix[17] <= joy_a[4];   // Space   P(2,1)
	joy_matrix[50] <= joy_k[3];   // keypad 8 P(6,2)
	joy_matrix[58] <= joy_k[2];   // keypad 2 P(7,2)
	joy_matrix[67] <= joy_k[1];   // keypad 4 P(8,3)
	joy_matrix[64] <= joy_k[0];   // keypad 6 P(8,0)
	joy_matrix[19] <= joy_k[4];   // keypad 0 P(2,3)
end

// Serial port (the P2000T's printer / V24 port) to the MiSTer UART: the
// CPU bit-bangs it, so the speed is whatever the program uses (monitor
// LPRINT 1200 baud, pc2p2000t 9600); set the same in the OSD's UART mode.
// With no UART mode the line idles and READY says "not ready" (nothing
// connected), as on a P2000T without a printer.
// Serial = Viditel 1200/75 (rtl/p2000_serial_split.sv): the terminal
// programs send at 75 baud 7E1 and receive at 1200 7E1; the adapter turns
// both directions into 8N1 at the UART speed.
wire ser_on = uart_mode != 8'd0;
wire ser_txd, ser_txd_out, ser_rxd_in;
reg  [1:0] ser_rxs = 2'b11;
always @(posedge clk_sys) ser_rxs <= {ser_rxs[0], UART_RXD};
p2000_serial_split #(.CLK_HZ(60000000)) ser_split
(
	.clk     (clk_sys    ),
	.enable  (status[21] ),
	.baud_out(uart_speed ),
	.in_txd  (ser_txd    ),
	.out_txd (ser_txd_out),
	.in_rxd  (ser_on ? ser_rxs[1] : 1'b1),
	.out_rxd (ser_rxd_in )
);
assign UART_TXD = ser_on ? ser_txd_out : 1'b1;

wire beeper, HSync, VSync, HBlank, VBlank, R, G, B;

p2000t machine
(
	.clk         (clk_sys          ),
	.reset       (reset            ),
	.ce_cpu_p    (ce_cpu_p         ),
	.ce_cpu_n    (ce_cpu_n         ),
	.ce_pix      (ce_pix           ),
	.mem_size    (disk_en ? 2'd3 : {cfg[3], cfg[3] ? cfg[2] : ~cfg[2]}),   // -> 0 16, 1 32, 2 40, 3 80 KB (disks: 80)
	.disk_en     (disk_en          ),
	.coboard_en  (coboard_en       ),
	.fd_mounted  (img_mounted[2:1] ),
	.fd_readonly (img_readonly     ),
	.fd_size     (img_size         ),
	.fd_wprot    (status[26]       ),
	.fd_lba      (fd_lba           ),
	.fd_rd       (fd_rd            ),
	.fd_wr       (fd_wr            ),
	.fd_ack      (sd_ack[2:1]      ),
	.fd_buff_addr(sd_buff_addr     ),
	.fd_buff_dout(sd_buff_dout     ),
	.fd_buff_din (fd_buff_din      ),
	.fd_buff_wr  (sd_buff_wr       ),
	.fd_busy     (fd_busy          ),

	.ddr_busy    (DDRAM_BUSY       ),
	.ddr_addr    (DDRAM_ADDR       ),
	.ddr_rd      (DDRAM_RD         ),
	.ddr_we      (DDRAM_WE         ),
	.ddr_din     (DDRAM_DIN        ),
	.ddr_be      (DDRAM_BE         ),
	.ddr_dout    (DDRAM_DOUT       ),
	.ddr_dout_ready(DDRAM_DOUT_READY),
	.model_m     (model_m          ),
	.crom_wr     (ioctl_wr && crom_dl),
	.crom_addr   (ioctl_addr[11:0] ),
	.crom_data   (ioctl_dout       ),
	.rom_wr      (ioctl_wr && (rom_dl || cart_dl)),
	.rom_addr    (cart_dl ? ioctl_addr[14:0] + 15'h1000 : ioctl_addr[14:0]),
	.rom_data    (ioctl_dout       ),
	.cart_end    (cart_end         ),
	.kbd_matrix  (kbd_matrix | joy_matrix),
	.cas_fwd     (cas_fwd          ),
	.cas_rev     (cas_rev          ),
	.cas_wda     (cas_wda          ),
	.cas_wdc     (cas_wdc          ),
	.cas_cip     (cas_cip          ),
	.cas_bet     (cas_bet          ),
	.cas_wen     (cas_wen          ),
	.cas_rdc     (cas_rdc          ),
	.cas_rda     (cas_rda          ),
	.ser_txd     (ser_txd          ),
	.ser_rxd     (ser_rxd_in       ),
	.ser_ready_n (!ser_on          ),
	.beeper      (beeper           ),
	.vid_r       (R                ),
	.vid_g       (G                ),
	.vid_b       (B                ),
	.hsync       (HSync            ),
	.vsync       (VSync            ),
	.hblank      (HBlank           ),
	.vblank      (VBlank           ),
	.dbg_a       (), .dbg_di(), .dbg_do(), .dbg_m1_n(), .dbg_mreq_n(), .dbg_iorq_n(),
	.dbg_rd_n    (), .dbg_wr_n(), .dbg_rfsh_n(), .dbg_int_n(), .dbg_reg()
);

///////////////////////   AUDIO   ////////////////////////////////
// 1-bit beeper (port 50 bit 0) as +/- a fixed level (signed; 0 while the bit
// has not changed for 50 ms, so no DC when silent), plus the tape's read
// clock at a lower level with Tape audio On while the deck moves.

reg [21:0] beep_idle = 0;
reg        beep_q = 0;
always @(posedge clk_sys) begin
	beep_q <= beeper;
	if (beeper != beep_q) beep_idle <= 0;
	else if (beep_idle != 22'h3FFFFF) beep_idle <= beep_idle + 1'd1;
end
wire        beep_on  = beep_idle < 22'd3000000;
wire [15:0] beep_s   = !beep_on ? 16'd0 : beeper ? 16'sd6000 : -16'sd6000;
wire        tape_snd = status[18] && tape_moving;
wire [15:0] tape_s   = !tape_snd ? 16'd0 : cas_rdc ? 16'sd2000 : -16'sd2000;
wire [15:0] mix      = beep_s + tape_s;

assign AUDIO_L = mix;
assign AUDIO_R = mix;

///////////////////////   LEDS   /////////////////////////////////

assign LED_USER = ioctl_download || tape_dl || tape_moving || fd_busy;

///////////////////////   TAPE OVERLAY   //////////////////////////
// Status bar while the deck moves; "TYPE CLOAD <ret>" while a mounted tape
// has not moved since the mount / rewind (every tape in the corpus is a
// BASIC 'B' file: CLOAD loads and starts it). BASIC also loads the first
// program by itself at power-on when a tape is in the deck. The hint goes
// when Return is pressed. (tape-standard.md rules 19-28)

reg hint_gone = 0, tape_played = 0;
reg ps2_key_q = 0;
always @(posedge clk_sys) begin
	ps2_key_q <= ps2_key[10];
	if (tape_dl || status[6] || status[7]) begin hint_gone <= 0; tape_played <= 0; end
	else begin
		if (ps2_key[9] && ps2_key[8:0] == 9'h05A && ps2_key[10] != ps2_key_q) hint_gone <= 1;
		if (tape_moving) tape_played <= 1;
	end
end
wire hint_load = tape_loaded && !tape_blank && !tape_moving && !tape_played && !hint_gone;
//                          T    Y    P    E   ' '   C    L    O    A    D   ' '  ret
wire [175:0] txt_load = {"TYPE CLOAD ", 8'h01, 80'd0};

wire [223:0] ov_status;
wire         ov_req, ov_ack;
p2000_tape_status tape_status
(
	.clk       (clk_sys          ),
	.rewind    (tape_dl || status[6] || status[7]),
	.loaded    (tape_loaded      ),
	.playing   (tape_moving      ),
	.fast      (turbo_active     ),
	.sec_tick  (tape_sec         ),
	.sec_back  (tape_sec_back    ),
	.total_sec (tape_total       ),
	.total_ok  (tape_total_ok    ),
	.position  (tape_pos         ),
	.data_start(25'd0            ),
	.data_end  (tape_len         ),
	.hint_show (hint_load        ),
	.hint_len  (5'd12            ),
	.hint_text (txt_load         ),
	.status    (ov_status        ),
	.req       (ov_req           ),
	.ack       (ov_ack           )
);

///////////////////////   VIDEO   ////////////////////////////////
// PAL raster from rtl/p2000_video.sv: 64 us lines, 313 lines (50 Hz,
// non-interlaced), ce_pix 12 MHz (SAA5050 half-dots), 480 x 240 active.
// Original aspect: PAL square pixels are 7.375 MHz, so 480 pixels at 12 MHz
// are 480 * 7.375 / 12 = 295 square pixels: 295 : 240 = 59 : 48 (1.229).
// CLK_VIDEO = clk_sys = 60 MHz (5x ce_pix).
// P2000M (rtl/p2000m_video.sv): 12 MHz dots, 312 lines, 640 x 288 active;
// 640 pixels = 53.33 us of a 52 us 4:3 PAL line, 288 of 288 lines:
// 53.33 / 52 * 4 : 3 = 41 : 30.

wire [1:0] ar  = status[9:8];
wire [2:0] sfx = status[14:12];          // 0 None, 1 HQ2x, 2-4 CRT 25/50/75%
wire [2:0] sl  = sfx ? sfx - 3'd1 : 3'd0;
wire       scandoubler = sfx != 3'd0 || forced_scandoubler;

assign CLK_VIDEO = clk_sys;
assign VGA_SL = sl[1:0];

// P2000M: one bit of monochrome in the chosen phosphor colour
wire [1:0]  phos = status[24:23];
wire [23:0] m_col = phos == 2'd1 ? 24'hFFB000 : phos == 2'd2 ? 24'hF2F0E6 : 24'h00FF41;
wire [23:0] rgb_in = model_m ? (R ? m_col : 24'h000000) : {{8{R}}, {8{G}}, {8{B}}};

wire [23:0] ov_rgb;
p2000_tape_overlay #(.FACTOR(4'd6)) tape_overlay
(
	.clk     (clk_sys          ),
	.ce_pix  (ce_pix           ),
	.hblank  (HBlank           ),
	.vblank  (VBlank           ),
	.enable  (!status[15]      ),
	.status  (ov_status        ),
	.req     (ov_req           ),
	.ack     (ov_ack           ),
	.rgb_in  (rgb_in           ),
	.rgb_out (ov_rgb           )
);

wire vga_de;

video_freak video_freak
(
	.CLK_VIDEO  (CLK_VIDEO  ),
	.CE_PIXEL   (CE_PIXEL   ),
	.VGA_VS     (VGA_VS     ),
	.HDMI_WIDTH (HDMI_WIDTH ),
	.HDMI_HEIGHT(HDMI_HEIGHT),
	.VGA_DE     (VGA_DE     ),
	.VIDEO_ARX  (VIDEO_ARX  ),
	.VIDEO_ARY  (VIDEO_ARY  ),
	.VGA_DE_IN  (vga_de     ),
	.ARX        ((!ar) ? (model_m ? 12'd41 : 12'd59) : (ar - 1'd1)),
	.ARY        ((!ar) ? (model_m ? 12'd30 : 12'd48) : 12'd0),
	.CROP_SIZE  (12'd0      ),
	.CROP_OFF   (5'd0       ),
	.SCALE      ({ 1'b0, status[11:10] })
);

video_mixer #(.LINE_LENGTH(640), .GAMMA(1)) video_mixer
(
	.CLK_VIDEO  (CLK_VIDEO  ),
	.CE_PIXEL   (CE_PIXEL   ),
	.ce_pix     (ce_pix     ),
	.scandoubler(scandoubler),
	.hq2x       (sfx == 3'd1),
	.gamma_bus  (gamma_bus  ),
	.R          (ov_rgb[23:16]),
	.G          (ov_rgb[15:8] ),
	.B          (ov_rgb[7:0]  ),
	.HSync      (HSync      ),
	.VSync      (VSync      ),
	.HBlank     (HBlank     ),
	.VBlank     (VBlank     ),
	.HDMI_FREEZE(HDMI_FREEZE),
	.freeze_sync(           ),
	.VGA_R      (VGA_R      ),
	.VGA_G      (VGA_G      ),
	.VGA_B      (VGA_B      ),
	.VGA_VS     (VGA_VS     ),
	.VGA_HS     (VGA_HS     ),
	.VGA_DE     (vga_de     )
);

endmodule
