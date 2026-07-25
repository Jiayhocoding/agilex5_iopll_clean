# Agilex 5 HVIO IOPLL Reconfiguration Baseline

Checkpoint date: 2026-07-25
Branch: `feature/iopll-runtime-reconfig`
Base commit: `8c6561c` ("Initial commit: Agilex 5 IOPLL project")
Quartus version recorded in project: 25.1.1 Build 125 Pro Edition (`agilex5_iopll_clean.qsf:27`)
Target device: `A5ED013BB32AE4SCS`, family "Agilex 5" (`agilex5_iopll_clean.qsf:34-35`)

Every "confirmed" statement below cites a file and line in this repository.
Anything that could not be proven from repository contents is marked
**[unverified]** and must not be repeated elsewhere as fact.

---

## Baseline status

- **This is an unverified repository checkpoint.** It records what the source
  files say, not what the hardware does.
- **It has not yet been recompiled on this laptop.** No compilation output
  exists in the working tree: `output_files/`, `db/`, and `incremental_db/`
  are all absent, even though `agilex5_iopll_clean.qsf:28` sets
  `PROJECT_OUTPUT_DIRECTORY output_files`. There is therefore no Fitter
  report, no Timing Analyzer report, and no Assembler output to inspect.
- **It has not yet been revalidated on DE25 hardware.** No capture data,
  log, or report in this repository records a run on the board.
- **Existing readback behavior must not be treated as proof that the register
  protocol is correct.** A read that returns a plausible-looking value proves
  only that the bus did not hang. It does not prove the address decoded as
  intended, that the byte order was right, or that the field layout was
  interpreted correctly.
- One artifact in the tree is easy to mistake for documentation and is not:
  `serv_req_info.txt` is a Quartus GUI crash dump
  (`std::out_of_range` in `RPWQ_MASTER_DETAIL_WND::open_detail`,
  `serv_req_info.txt:4-9`, dated Thu Jul 23 17:48:20 2026,
  `serv_req_info.txt:55-57`). It contains no design or register information.

---

## Confirmed repository configuration

### One active IOPLL instance

- Exactly one instantiation in the RTL: `u_iopll_core`
  (`rtl/iopll_clean_top.sv:55-68`).
- The generated system wrapper instantiates exactly one PLL variant:
  `iopll_0` (`ip/iopll_core/synth/iopll_core.v:19-30`).
- The project references exactly one IOPLL IP file:
  `agilex5_iopll_clean.qsf:39` (`ip/iopll_core.ip`). The only other IP is the
  reset release core (`agilex5_iopll_clean.qsf:38`), which exposes just
  `ninit_done` (`ip/reset_release_core/synth/reset_release_core.v:6-8`).

### Active generated wrapper and QIP variant

The variant hash is **`ig3dxua`**. This must be stated explicitly because the
generation directory contains three variants and only one is compiled:

| Variant | Compiled? | Distinguishing parameter |
|---|---|---|
| `ig3dxua` | **yes** | `gui_en_hvio_reconf "true"`, refclk 50.0 MHz |
| `4gwtl5y` | no | `gui_en_hvio_reconf "false"` (`..._4gwtl5y_all_ip_params.tcl:47`) |
| `yganqsy` | no | `gui_reference_clock_frequency "100.0"`, `multiply_factor "32"` (`..._yganqsy_all_ip_params.tcl:54,427`) |

Evidence that `ig3dxua` is the active one:

- `ip/iopll_core/iopll_core.qip:10` — `OCS_IP_HASH "ig3dxua"`
- `ip/iopll_core/iopll_core.qip:46` — the only `VERILOG_FILE` for the PLL
  variant: `altera_iopll_2000/synth/iopll_core_altera_iopll_2000_ig3dxua.v`
- `ip/iopll_core/iopll_core.qip:49` — the only `SDC_ENTITY_FILE`:
  `..._ig3dxua.sdc`, carrying `-no_sdc_promotion` and
  `-read_during_post_syn_and_post_fit_timing_analysis`
- `ip/iopll_core/synth/iopll_core.v:19` instantiates
  `iopll_core_altera_iopll_2000_ig3dxua`

The other two variants are stale generation products. They are not referenced
by the QIP and do not affect compilation, but they are an easy file to edit by
mistake.

### Clocking parameters

All values below are from the compiled wrapper
`ip/iopll_core/altera_iopll_2000/synth/iopll_core_altera_iopll_2000_ig3dxua.v`:

| Item | Value | Line |
|---|---|---|
| Reference clock frequency | `ref_clk_0_freq(32'd50000000)` | `:177` |
| PFD clock frequency | `pfd_clk_freq(32'd50000000)` | `:175` |
| N (reference divider) | `ref_clk_n_div(1)` | `:180` |
| M (feedback multiplier) | `fb_clk_m_div(64)` | `:104` |
| C0 (output 0 divider) | `out_clk_0_c_div(32)` | `:105` |
| VCO frequency | `vco_clk_freq(36'd3200000000)` | `:186` |
| outclk0 frequency | `out_clk_0_freq(36'd100000000)` | `:111` |
| outclk0 drives core | `out_clk_0_core_en("TRUE")` | `:106` |
| outclk0 phase | `out_clk_0_phase_ps(0)`, `out_clk_0_phase_shifts(0)` | `:112-113` |
| Compensation mode | `compensation_mode("COMPENSATION_MODE_DIRECT")` | `:99` |
| Cascade mode | `cascade_mode("CASCADE_MODE_STANDALONE")` | `:95` |

Cross-check: 50 MHz x 64 / 32 = 100 MHz. The generated SDC parameter table
states the same ratio independently —
`..._ig3dxua_parameters.tcl:61-62` (`multiply_by 64`, `divide_by 32`) with
`period 20.000` at `..._ig3dxua_parameters.tcl:24`.

Confirming values in the IP definition:
`ip/iopll_core.ip:864-868` (`gui_reference_clock_frequency 50.0`) and
`..._ig3dxua_all_ip_params.tcl:165` (`gui_output_clock_frequency0 "100.0"`).

### Other PLL outputs are disabled

`out_clk_1` through `out_clk_6` all carry `core_en("FALSE")`:
`..._ig3dxua.v:115, 124, 133, 142, 151, 160`.
Only bit 0 of the output bus is used —
`..._ig3dxua.v:65-66` ties `outclk[6:1]` to an unused wire and assigns
`outclk_0 = outclk[0]`. The IP parameter agrees:
`..._ig3dxua_all_ip_params.tcl:78` (`gui_number_of_clocks "1"`).

Downstream, `outclk_0` reaches exactly one fabric consumer: the retained
`probe_counter` (`rtl/iopll_clean_top.sv:67, 83-103`).

### HVIO reconfiguration is enabled

- `ip/iopll_core.ip:829-833` — `gui_en_hvio_reconf` = **true**
- `..._ig3dxua_all_ip_params.tcl:47` — same

This is the parameter that creates the `core_avl_*` port group. Note the
neighbouring reconfiguration options are **off**, and they are different
mechanisms:

- `ip/iopll_core.ip:824-828` — `gui_en_reconf` = false (legacy
  `reconfig_to_pll` interface; correspondingly tied off at `..._ig3dxua.v:49-50`)
- `ip/iopll_core.ip:834-838` — `gui_en_iossm_reconf` = false (Calibration IP path)
- `..._ig3dxua_all_ip_params.tcl:99` — `gui_enable_permit_cal` = false
- `..._ig3dxua_all_ip_params.tcl:102` — `gui_enable_mif_dps` = false

**The reconfiguration hardware path exists and is enabled. The RTL simply does
not use it.** These are separate facts and should not be collapsed into
"reconfiguration is unavailable".

### Dedicated dynamic phase-shift ports are disabled

- `ip/iopll_core.ip:844-848` — `gui_en_dps_ports` = false
- `..._ig3dxua_all_ip_params.tcl:50` — same
- Physical consequence, visible in the wrapper: `..._ig3dxua.v:201-205` leaves
  `.dps_cnt_sel()`, `.dps_num_phase_shifts()`, `.dps_phase_done()`,
  `.dps_phase_en()`, `.dps_up_dn()` all unconnected, and `..._ig3dxua.v:54-55,
  58-59, 67-68, 75` tie the corresponding internal wires to constants.

**[unverified]** Whether phase adjustment remains reachable over the HVIO
`core_avl` path with these dedicated ports disabled is not determinable from
this repository. It requires official documentation. Do not assume either way.

### Other confirmed settings worth recording

- PLL lock output is enabled: `..._ig3dxua_all_ip_params.tcl:61`
  (`gui_use_locked "true"`), port at `ip/iopll_core/synth/iopll_core.v:8`.
- Operation mode `direct` (`..._ig3dxua_all_ip_params.tcl:69`).
- PLL user base address is 0, so register offsets need no adjustment:
  `..._ig3dxua.v:94` (`base_address(11'd0)`) and `ip/iopll_core.ip:839-843`
  (`gui_user_base_address` = 0).
- Refclk is **not** declared as a global-clock source:
  `ip/iopll_core.ip:874-878` (`gui_use_coreclk` = false). This interacts with a
  QSF assignment — see "Timing and routing items requiring reports".

---

## Current RTL sequence

The startup FSM lives at `rtl/iopll_clean_top.sv:174-288`. It performs exactly
two bus transactions and then stops permanently.

1. **Wait for lock**, requiring `pll_locked_sync` high for 8 consecutive
   `CLOCK_50` cycles (`rtl/iopll_clean_top.sv:223-234`).
2. **Write `0x00000001` to address `0x010`**
   (`rtl/iopll_clean_top.sv:237-243`: `cmd_address <= 9'h010;`
   `cmd_writedata <= 32'h0000_0001;`).
3. **Read a 32-bit value from address `0x05C`**
   (`rtl/iopll_clean_top.sv:253-259`: `cmd_address <= 9'h05C;` with
   `cmd_write <= 1'b0`), latched into `c0_readback`
   (`rtl/iopll_clean_top.sv:261-268`).
4. **Halt** in `SEQ_COMPLETE` (`rtl/iopll_clean_top.sv:270-273`), holding the
   captured value. There is no re-arm path; only reconfiguration of the FPGA
   restarts it.

Note the address is `0x05C`, not `0x050`.

### Repository comments describe these as HVIO enable and C0 read

- `rtl/iopll_clean_top.sv:165-167`:
  "Write 0x00000001 to address 0x010. / This enables the HVIO IOPLL
  reconfiguration registers. / Read C0 from address 0x05C."
- `rtl/iopll_clean_top.sv:170-171` states the sequence deliberately writes no
  C0, M, N, reset, calibration, or phase setting.

### These register meanings are not independently documented inside the repository

A search across `.ip`, `.sopcinfo`, `.qip`, `.tcl`, `.html`, `.stp`, and
`.txt` files found **no register map, address decode table, or offset
definition** anywhere in the tree. The comments above are the sole source.

**They are therefore assertions, not evidence.** [unverified]

### Previously observed readback value

A readback of **`0x00800D01`** was reported from an earlier session.

**[unverified — and not present in this repository.]** No capture file, log,
or report in the tree records this value; it is carried here only as a note.
Even taken at face value it is not proof of correct register decoding, for
three independent reasons:

1. It does not establish that `0x05C` is the C0 register.
2. It does not establish the byte order in which the four bytes were assembled
   (see the next section — the master assembles bytes in a fixed order with no
   protocol confirmation).
3. It does not establish the field layout, so no divider value can be derived
   from it yet.

### Observation coverage gap

The SignalTap configuration `iopll_first_read.stp` samples on `CLOCK_50`
(single instance `auto_signaltap_0`, sample depth 512) and taps:
`avl_address`, `avl_read`, `avl_write`, `avl_readdata`, `avl_writedata`,
`avl_done`, `avl_error`, `cmd_start`, `cmd_write`, `c0_readback`,
`c0_read_valid`, `register_enable_done`, `sequence_complete`, `pll_locked`,
`pll_locked_sync`, `master_rst_n`, `ninit_done`.

It does **not** tap `seq_state`, `sequence_error`, `pll_clk_rst_n`, or
`probe_counter` (all confirmed absent from the file). Consequences:

- If the FSM latches into `SEQ_ERROR` (`rtl/iopll_clean_top.sv:275-278`), the
  state is not directly observable; only the `avl_error` pulse would be seen.
- `probe_counter` is in the 100 MHz domain and would need a second SignalTap
  instance clocked by `pll_clk_100m`; it is currently retained only by the
  `(* noprune *)` attribute at `rtl/iopll_clean_top.sv:94`.

---

## HVIO interface characteristics

### Port widths

- `core_avl_address` is **9-bit**:
  `ip/iopll_core/synth/iopll_core.v:10`, `rtl/hvio_avl_master.sv:29`.
- `core_avl_writedata` and `core_avl_readdata` are **8-bit**:
  `ip/iopll_core/synth/iopll_core.v:13, 15`;
  `rtl/hvio_avl_master.sv:31, 33`.
- The bus clock is driven from `CLOCK_50`
  (`rtl/iopll_clean_top.sv:61`, `.core_avl_clk(CLOCK_50)`), the same clock the
  master runs on (`rtl/iopll_clean_top.sv:140`). **This interface is
  synchronous, not a clock-domain crossing.**

### The current master streams four bytes while holding the same address

`core_avl_address` is latched once, in `STATE_IDLE`, and never changes during
the transaction (`rtl/hvio_avl_master.sv:107`). The 32-bit payload is then
serialised byte-by-byte against that single fixed address:

- Write: `rtl/hvio_avl_master.sv:178-228` — cycles 0-3 emit `0x00`, cycle 4
  presents `[7:0]`, cycles 5-7 present `[15:8]`, `[23:16]`, `[31:24]`, cycle 8
  re-presents `[31:24]`, cycle 9 deasserts.
- Read: `rtl/hvio_avl_master.sv:137-164` — cycles 0-5 are **discarded**
  (`:156-158`), and cycles 6, 7, 8, 9 are assembled into `[7:0]`, `[15:8]`,
  `[23:16]`, `[31:24]` respectively (`:139-149`).

### Fixed-cycle latency, no waitrequest or readdatavalid

- The IP exposes no flow-control port at all. The complete port list is
  `ip/iopll_core/synth/iopll_core.v:6-17`: `refclk`, `locked`, `rst`,
  `core_avl_address`, `core_avl_clk`, `core_avl_read`, `core_avl_readdata`,
  `core_avl_write`, `core_avl_writedata`, `outclk_0`. There is no
  `waitrequest`, `readdatavalid`, `busy`, or calibration-done signal.
- The master compensates with hard-coded timing: the read-latency comment at
  `rtl/hvio_avl_master.sv:127-135`, and a mandatory five idle cycles enforced
  at `rtl/hvio_avl_master.sv:235-248` (`gap_count == 3'd4` then `done`).
- The `busy`/`done`/`error` outputs (`rtl/hvio_avl_master.sv:21-23`) are
  generated **inside the master from its own counters**; they carry no
  information from the PLL.

**[unverified]** The 10-cycle transaction shape, the 0-5 discard window, and
the 5-cycle gap are all assumptions. Nothing in this repository confirms them.

### Do not reinterpret this interface as standard Avalon-MM

The generated port comments describe every signal as belonging to an IOSSM
conduit, not a memory-mapped slave — for example
`ip/iopll_core/synth/iopll_core.v:10` ("AVL interface address port from
IOSSM") through `:15`. The IP definition classifies the group as a conduit:
`ip/iopll_core.ip:2074` (`altera:type="conduit" altera:dir="end"`).

### Do not change to incrementing byte addresses without evidence

Whether the four bytes of a 32-bit register belong at one fixed address or at
four consecutive addresses is **[unverified]** and is the single highest-risk
open item in this baseline. If the correct protocol turns out to use
incrementing addresses, then `rtl/hvio_avl_master.sv:107` latching the address
once is a functional defect and the reported `0x00800D01` readback is
meaningless.

Do not change this behaviour except on the basis of official Agilex 5 HVIO
IOPLL documentation or generated design evidence.

---

## Confirmed design defects

These are provable from source alone and do not depend on any report.

### `pll_clk_rst_n` is not qualified by `pll_locked`

`rtl/iopll_clean_top.sv:83-92`. The reset synchroniser's only assertion source
is `ninit_done`; neither the sensitivity list nor the condition references
`pll_locked`. Release requires only `ninit_done == 0` plus two `pll_clk_100m`
edges.

Two aggravating details:

- The release path is clocked by `pll_clk_100m` itself
  (`rtl/iopll_clean_top.sv:83`) — the very clock whose validity is in question
  before lock.
- `probe_counter` starts immediately on that release, ungated
  (`rtl/iopll_clean_top.sv:96-103`).

This is inconsistent with the control domain, which *does* wait for lock
(`rtl/iopll_clean_top.sv:223-234`).

### PLL loss-of-lock does not automatically reassert downstream reset

`ninit_done` is deasserted once the device enters user mode and stays low
(`rtl/iopll_clean_top.sv:8-9`). Since it is the only assertion source
(`rtl/iopll_clean_top.sv:83-84`), nothing can re-clear
`pll_clk_reset_sync_ff` after a loss of lock.

### PLL reset is tied inactive and self-reset is disabled

- `rtl/iopll_clean_top.sv:58` — `.rst(1'b0)`, hard-tied.
- `..._ig3dxua.v:181` — `.self_reset_en("FALSE")`, from
  `..._ig3dxua_all_ip_params.tcl:66` (`gui_pll_auto_reset "false"`).

Combined with the previous item: after a loss of lock the design has no
recovery mechanism at all, in either hardware or RTL.

### Runtime reconfiguration and its supporting behaviours are not implemented

None of the following exist anywhere in `rtl/`: frequency change, phase
change, PLL reset sequencing, recalibration, stable-relock wait, timeout
recovery, or rollback to a known-good setting. The FSM
(`rtl/iopll_clean_top.sv:174-288`) has one terminal success state
(`SEQ_COMPLETE`, `:270-273`) and one terminal failure state (`SEQ_ERROR`,
`:275-278`), neither of which retries or restores anything.

---

## Timing and routing items requiring reports

**None of the items in this section are confirmed.** Each requires a Fitter or
Timing Analyzer report, and none exists in the tree yet. Recorded here so the
first compilation can answer them in one pass.

### Whether the generated IP SDC creates the reference clock in the active netlist

The generated SDC creates the reference clock **conditionally**:

```tcl
# iopll_core_altera_iopll_2000_ig3dxua.sdc:117-126
if {$is_fpga_pin && !$exists} {
    create_clock -period $period -waveform [list 0 $half_period] \
        -name $name $port_node_name -add
}
```

The project SDC does not create it: `constraints/iopll_clean.sdc:9-12` has the
`create_clock` for `CLOCK_50` commented out. The only active `create_clock` in
the project SDC is for JTAG TCK (`constraints/iopll_clean.sdc:114-119`).

A trap worth recording: the static value in
`..._ig3dxua_parameters.tcl:20` reads `is_fpga_pin false`, but that is a
generation-time placeholder. The value is **recomputed at runtime** by netlist
traversal — `..._ig3dxua_pin_map.tcl:687` sets `ref_is_fpga_pin true` when the
refclk traces back to a dedicated input pin, and `:392` copies it into the
clock dictionary. Reading the static value alone leads to the wrong
conclusion. [unverified — needs the STA report to settle]

### The actual generated reference-clock name

If created, the clock is named from `..._ig3dxua_parameters.tcl:23`:
`"__inst_name___refclk"` — i.e. `<instance>_refclk`, **not** `CLOCK_50`.

Practical consequence for later work: any `set_input_delay -clock CLOCK_50`,
`set_clock_groups -group {CLOCK_50}`, or `get_clocks CLOCK_50` would fail to
match. The multi-frequency constraint work anticipated at
`constraints/iopll_clean.sdc:19-20` will hit this. [unverified]

### Whether `CLOCK_50` has any unconstrained paths

Follows directly from the two items above. Needs the Unconstrained Paths
report. [unverified]

A specific interaction to check: `agilex5_iopll_clean.qsf:48` forces
`GLOBAL_SIGNAL ON` onto `CLOCK_50`, while the IP was generated with
`gui_use_coreclk = false` (`ip/iopll_core.ip:874-878`, "Refclk source is
global clock"). The traversal that decides `is_fpga_pin` is explicitly
depth-limited to avoid global clocks
(`..._ig3dxua_pin_map.tcl:670-678`, comment: "depth 10 so that we don't
include global clocks"). If a global buffer alters the fan-in topology enough
that the traversal returns `false`, no `create_clock` is emitted and
`CLOCK_50` ends up entirely unconstrained. This is a **possibility to check,
not a finding**. [unverified]

### Whether `outclk0` is placed on GCLK or regional clock routing

There is **no explicit assignment**: the only `GLOBAL_SIGNAL` line in the
entire repository is `agilex5_iopll_clean.qsf:48`, targeting `CLOCK_50`. No
QSF, QIP, IP, or pin-map file assigns anything to `pll_clk_100m` / `outclk_0`.

Placement is therefore left to Fitter auto-promotion. With only 32 flops of
fan-out (`probe_counter`, `rtl/iopll_clean_top.sv:94-103`), promotion is
plausible but not guaranteed. Needs the Fitter "Global & Other Fast Signals"
report. [unverified]

### Whether the synchronizer chains are recognized by Quartus

Chains present: `rtl/iopll_clean_top.sv:113-122` (`pll_locked_meta` →
`pll_locked_sync`), `:27-39` (`master_rst_n`), `:80-92` (`pll_clk_rst_n`). All
are conventional two-stage structures.

`SYNCHRONIZER_IDENTIFICATION` is not set anywhere in
`agilex5_iopll_clean.qsf`, so the Quartus default applies. Needs the Fitter
"Synchronizer Summary" to confirm recognition. [unverified]

**Note for future reviewers:** `ASYNC_REG` is a Xilinx/Vivado attribute and has
no effect in Quartus. Do not add it. The Quartus equivalents are the global
`SYNCHRONIZER_IDENTIFICATION` setting and `PRESERVE_REGISTER`.

### Already-handled item, recorded so it is not re-investigated

`ninit_done` originates in the reset-release IP, whose own SDC creates
`internal_clk` and places it in an asynchronous clock group:
`ip/reset_release_core/altera_s10_user_rst_clkgate_1949/synth/altera_s10_user_rst_clkgate_fm.sdc:30-32`.
Recovery/removal paths from it are therefore already cut.

---

## Open questions blocking functional reconfiguration

Every item here must be answered from official Agilex 5 HVIO IOPLL
documentation before reconfiguration RTL is written. All are currently
**[unverified]**.

1. **Official meaning and behaviour of address `0x010`.** Is it the HVIO
   reconfiguration enable? Which bit? Is it self-clearing, level-held, or
   write-once? Must it stay set for subsequent accesses?
2. **Official meaning and bit fields of address `0x05C`.** Is it C0? What is
   the field layout — divider high/low counts, bypass bit, odd-duty bit? How
   should `0x00800D01` decode if that reading was genuine?
3. **Byte order for 32-bit register transactions.** The master assumes
   little-endian assembly on read (`rtl/hvio_avl_master.sv:139-149`) and
   little-endian emission on write (`rtl/hvio_avl_master.sv:188-210`).
   Unconfirmed.
4. **Whether four bytes use one fixed address or incrementing addresses.**
   See the HVIO section — this determines whether
   `rtl/hvio_avl_master.sv:107` is correct or is a defect.
5. **Required PLL reset sequence.** What must be asserted, in what order, and
   for how long, around a divider change — given that `.rst` is currently tied
   to `1'b0` (`rtl/iopll_clean_top.sv:58`).
6. **Required recalibration sequence.** Whether HVIO reconfiguration requires
   a calibration step, given `gui_enable_permit_cal = false`
   (`..._ig3dxua_all_ip_params.tcl:99`) while the wrapper hard-ties
   `.permit_cal(1'b1)` (`..._ig3dxua.v:216`) — these appear to disagree and
   the discrepancy should be resolved before relying on either.
7. **Completion, lock, timeout, and rollback requirements.** How completion is
   signalled when the IP exposes no done/busy port
   (`ip/iopll_core/synth/iopll_core.v:6-17`); how long relock may take; what
   the design should do if lock never returns.

---

## Next implementation milestone

### Preserve the current RTL and IP configuration

No change to `rtl/`, `agilex5_iopll_clean.qsf`, `constraints/iopll_clean.sdc`,
`ip/`, or `iopll_first_read.stp` as part of this checkpoint. This commit adds
documentation only.

### First verify the official HVIO register and byte-stream protocol

Answer open questions 1-4 before writing any RTL. Questions 3 and 4 in
particular gate whether the existing master is correct at all.

Two read-only verification steps are available without editing anything and
without a full compile:

- Run Analysis & Synthesis plus Fitter only (no Assembler, no programming).
  That single pass answers every item in "Timing and routing items requiring
  reports" — via the Fitter "Global & Other Fast Signals" and "Synchronizer
  Summary" reports, and the Timing Analyzer "Clocks" and "Unconstrained Paths"
  reports.
- Or, for the SDC questions alone, query the existing netlist without writing
  to the project: `quartus_sta -s`, then `project_open`,
  `create_timing_netlist`, `read_sdc`, `update_timing_netlist`,
  `query_collection [get_clocks *]`, `report_clocks`, `report_ucp`.

Before the next board run, consider extending `iopll_first_read.stp` to cover
`seq_state` and `sequence_error` (see "Observation coverage gap"), otherwise a
failure will not be diagnosable.

### Then implement a no-op C0 write

The first write must change nothing:

1. Read the original value from `0x05C`.
2. Save it as the golden value.
3. Write the identical value back to `0x05C`.
4. Read back again.
5. Compare against the golden value.

This exercises the write path, the byte order, and the completion timing
without altering PLL behaviour. A mismatch at step 5 localises the fault to
the protocol rather than to the divider maths.

### Do not perform a functional frequency change until no-op write and recovery behaviour are verified

Both preconditions must hold: the no-op write must round-trip exactly, **and**
loss-of-lock recovery must exist. The second currently does not — see
"Confirmed design defects". A frequency change on the present design would
break lock with no path back.

---

## Appendix: primary evidence files

| Path | Role |
|---|---|
| `rtl/iopll_clean_top.sv` | Top level, reset logic, startup FSM |
| `rtl/hvio_avl_master.sv` | Fixed-cycle HVIO bus master |
| `agilex5_iopll_clean.qsf` | Device, files, `GLOBAL_SIGNAL`, SignalTap enable |
| `constraints/iopll_clean.sdc` | Project SDC (JTAG only; `CLOCK_50` commented out) |
| `ip/iopll_core.ip` | IOPLL IP parameter definitions |
| `ip/iopll_core/iopll_core.qip` | Selects the `ig3dxua` variant |
| `ip/iopll_core/synth/iopll_core.v` | System wrapper, authoritative port list |
| `.../synth/iopll_core_altera_iopll_2000_ig3dxua.v` | Compiled variant, PLL parameters |
| `.../synth/iopll_core_altera_iopll_2000_ig3dxua.sdc` | Conditional clock creation |
| `.../synth/iopll_core_altera_iopll_2000_ig3dxua_parameters.tcl` | Clock names, ratios, period |
| `.../synth/iopll_core_altera_iopll_2000_ig3dxua_pin_map.tcl` | Runtime `is_fpga_pin` traversal |
| `.../synth/iopll_core_altera_iopll_2000_ig3dxua_all_ip_params.tcl` | Full IP parameter dump |
| `iopll_first_read.stp` | SignalTap configuration |
