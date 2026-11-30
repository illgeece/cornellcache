# Refill Path in TL-Verilog: Implementation Guide (rev 4)

Rev 4 picks up where rev 3 ([cache-hit-miss-paths-guide.md](cache-hit-miss-paths-guide.md)) left off. Init, read hit and write hit all pass. This guide covers **Part 4.1, refill**, against the current `cache.tlv`.

Source tags are the same as rev 3:

| Tag | Document |
|---|---|
| **[TLX §n]** | TL-X 1d HDL Extension Syntax Specification |
| **[LAB]** | ECE 4750 Lab 3 handout (`ece4750-lab3-mem.pdf`) |
| **[REV3 §n]** | The rev 3 guide |
| **(verify)** | Not covered by the docs, or ambiguous. Confirm in Makerchip. |

Code blocks are skeletons. `...` marks logic for you to write. Tables with `?` are yours to fill in before you write the code. Signal names refer to the current `cache.tlv`, by section rather than line number, since lines move as you edit.

---

## 0. Where the project stands

| Area | State in `cache.tlv` | Needed for refill |
|---|---|---|
| FSM: I, TC, IN, RD, WD, W | Working, with wait self-loops on every SRAM access | RD and WD gain a second way in (from RU) |
| FSM: RR, RW, RU | `$StateRr` is entered from TC but has no exit. `$StateRw`, `$StateRu` are tied to `1'b0` | Arcs and state equations |
| Valid / dirty bits | `$ValidBits`, `$DirtyBits` flop vectors; set by IN and WD | RU sets valid and clears dirty |
| `$HitReg` | Captured in TC when the tag read returns | Nothing. A miss already records 0 |
| Test memory | **New.** `test_mem` in `\SV`, instanced in `\SV_plus` | Drive its request, consume its response |
| `memreq` fields | **New.** Placeholders marked `(you)` | Type and address for a line read |
| `memresp` fields | **New.** Decoded into `$memresp_data` etc. | Capture the data into a register |
| Test source / sink | 14 transactions, all hits | 7 more transactions that miss |

EP still has no exit, so **every test in this guide must miss on a clean line**. Line 0 is dirty after the write hit tests, so no new test may miss at index 0. Evict (Part 4.2) removes this restriction.

---

## 1. The test memory

`test_mem` sits on the cache's `memreq`/`memresp` channels and plays the role of main memory [LAB Fig. 1].

| Parameter / port | Meaning |
|---|---|
| `LAT` | Cycles from accepting a request to raising `memresp_val`. Set to 2 in the instance |
| `LINES` | Lines of backing store. 256 lines covers byte addresses `0x000`–`0xfff` |
| `memreq_val/rdy`, `memreq_msg[174:0]` | Request channel. `rdy` is high whenever the memory is idle |
| `memresp_val/rdy`, `memresp_msg[144:0]` | Response channel. **`memresp_val` stays high until you raise `memresp_rdy`** |

Behavior:
- **Preload.** The word at byte address `A` holds `32'h1000_0000 + A`. For example, the line at `0x30` holds `1000003c 10000038 10000034 10000030`, from word 3 down to word 0. You can work out any expected read value in your head.
- **Reads** return the whole 16B line. **Writes** store the line and respond with data 0 [LAB §1].
- The response copies `type`, `opaque` and `len` from the request and sets `test = 0`.
- One request at a time: `memreq_rdy` stays low until the previous response has been taken.
- It prints `MEM read:` / `MEM write:` on each request, and `MEM WARNING:` for anything it doesn't support (`len != 0`, an address that isn't line-aligned, an address past `LINES`).

> **Inits never reach memory** [LAB §4]. After `init 0x14 = cafef00d`, memory still holds `10000014` at `0x14`. If that line is ever replaced and refilled, a read returns `10000014`, not `cafef00d`. Test 20 in Part 7 checks exactly this.

---

## Part 2. The refill path at a glance

A miss on a clean line goes **I → TC → RR → RW → RU → RD or WD → W** [LAB Fig. 6].

| State | Job |
|---|---|
| RR | Send a line read to memory. Wait until memory accepts it |
| RW | Wait for the response. Capture the line when it arrives |
| RU | Write the line into the data array and the new tag into the tag array. Wait for both |
| RD / WD | Unchanged. The line is now present, so the original read or write proceeds as if it had hit |

Two facts carry the whole design:
- **After RU, the transaction is a hit.** RD and WD don't need to know it was a miss. Write-allocate falls out for free: RU brings the line in, then WD overwrites one word of it.
- **The response still reports a miss.** `$HitReg` was captured in TC, when the tag didn't match. Nothing after TC may recapture it [REV3 §3.1].

### 2.1 Arcs

| From | To | Condition |
|---|---|---|
| TC | RR | Already written: `$arc_tc_rr` |
| RR | RR | ? |
| RR | RW | ? |
| RW | RW | ? |
| RW | RU | ? |
| RU | RU | ? |
| RU | RD | ? |
| RU | WD | ? |

Hints:
- RR and RW are val/rdy handshakes. A transfer happens in the cycle where **both** `val` and `rdy` are high. Which side of each handshake does the cache own?
- RU writes both arrays, exactly like IN. You already have a signal for "both writes done".
- RU has two exits, so check them the way rev 3 says [REV3 §1.1, "Arc exclusivity"]: exactly one of the three RU arcs must be true in every RU cycle.

---

## Part 3. Step 1: arcs and state equations

Add the arcs to `/fsm`, then fix the state equations. Each new arc appears twice: once as a definition, once in its destination's OR.

```
   /fsm
      ...
      $arc_rr_rr = $StateRr && ...;
      $arc_rr_rw = $StateRr && ...;
      $arc_rw_rw = $StateRw && ...;
      $arc_rw_ru = $StateRw && ...;
      $arc_ru_ru = $StateRu && ...;
      $arc_ru_rd = $StateRu && ...;
      $arc_ru_wd = $StateRu && ...;
      ...
      $StateRd <= /top$reset ? 1'b0 : ($arc_tc_rd || $arc_rd_rd || ...);
      $StateWd <= /top$reset ? 1'b0 : (...);
      $StateRr <= /top$reset ? 1'b0 : (...);
      $StateRw <= /top$reset ? 1'b0 : (...);
      $StateRu <= /top$reset ? 1'b0 : (...);
```

- `$StateRw` and `$StateRu` are currently `<= 1'b0` with **no reset term**. Replace the whole line, reset included.
- Signals outside `/fsm` need `/top$` [REV3 §1.1g]. The memory handshake signals live at top level.
- Remove `/fsm$StateRu` from the `` `BOGUS_USE `` line once it's used.

**Checkpoint.** Compile with the placeholders still in place. It should build with no errors. Nothing exercises RR yet, so the 14 existing tests should still pass. If they don't, an RD or WD equation has broken.

---

## Part 4. Step 2: the memory request

Replace the `(you)` placeholders in the `memreq` section.

| Field | Width | Value for a refill | Source |
|---|---|---|---|
| `$memreq_type` | 3 | ? | `m5_` constant |
| `$memreq_opaque` | 8 | `8'h00` (already set) | — |
| `$memreq_addr` | 32 | ? | the `mkaddr` block [LAB Fig. 5] |
| `$memreq_len` | 4 | `4'd0`, a full line (already set) | [LAB §1] |
| `$memreq_data` | 128 | don't care for a read (already 0) | used by evict later |

And the handshake signals, which already exist in the input sigs section:

| Signal | In RR | In RW | In RU | Already right? |
|---|---|---|---|---|
| `$memreq_val` | ? | ? | ? | ? |
| `$memresp_rdy` | ? | ? | ? | ? |

- **Which tag goes in the address?** For a refill, it's the tag of the line you **want**, which comes from the request. Evict will need the tag of the line you're **throwing out**, from the tag array [REV3 §4.2]. Get this right now, and Part 4.2 becomes a mux instead of a rewrite.
- `mkaddr` is `{tag, 4'b0000}`. Your `$addr_tag` is 28 bits (the "tag" that also includes the index), so the result is 32 bits [LAB §2].
- When evict arrives, `$memreq_type` and `$memreq_addr` become muxes on ER vs. RR. A ternary now (`/fsm$StateEr ? ... : ...`) costs nothing.

---

## Part 5. Step 3: capturing the response

`memresp_msg` is only valid while `memresp_val` is high, and the memory drops it as soon as you take it. RU happens after that, so the line has to be held in a register, the `memresp_data_reg` in [LAB Fig. 5].

```
   $MemrespDataReg[127:0] <= ... ? $memresp_data : $MemrespDataReg;
```

| Question | Your answer |
|---|---|
| What is the enable? (one cycle, in RW) | ? |
| Does it need a reset? (Is it ever read before it's written?) | ? |

This is the same construct as `$ReadDataReg` and the hold registers [REV3 §1.2].

Remove the `$memresp_*` fields you now use from the `` `BOGUS_USE `` line. Leave the ones you don't use, such as `$memresp_test`.

---

## Part 6. Step 4: the refill update (RU)

RU is IN with two differences: the data is a whole line from memory instead of one word from the request, and it writes all 16 bytes.

### 6.1 SRAM requests

| Signal | IN | RU | Others |
|---|---|---|---|
| `$tag_req_val` | 1 | ? | TC (read/write) |
| `$tag_req_wen` | 1 | ? | |
| `$data_req_val` | 1 | ? | RD, WD |
| `$data_req_wen` | 1 | ? | WD |

The tag written in RU is `$addr_tag`, the same as IN. It's already wired to the tag array's `wdata`.

### 6.2 Data array write mux

Right now `$data_wdata` and `$data_wben` assume a one-word write (IN, WD). RU needs the full line. This is the `write_data_mux` [LAB Fig. 5].

| Signal | IN, WD | RU |
|---|---|---|
| `$data_wdata[127:0]` | `{4{$CachereqDataReg}}` (repl) | ? |
| `$data_wben[15:0]` | `16'h000f << {offset, 2'b00}` | ? |

```
   $data_wdata[127:0] = /fsm$StateRu ? ... : {4{$CachereqDataReg}};
   $data_wben[15:0]   = /fsm$StateRu ? ... : 16'h000f << {$CachereqAddrReg[3:2], 2'b00};
```

### 6.3 Valid and dirty

| Signal | Currently | After refill |
|---|---|---|
| `$valid_set` | `/fsm$StateIn && $both_wrs_done` | ? |
| `$dirty_clr` | `= $valid_set` | ? (does it need to change at all?) |

- A refilled line is **valid and clean**. A write miss makes it dirty one state later, when WD finishes. Check that your `$DirtyBits` equation gives `dirty_set` priority over `dirty_clr`, and decide whether they can ever be true in the same cycle.
- `$both_wrs_done` assumes both arrays accept their requests in the **same cycle** and use the same `LAT` (see the harness comment). RU drives both from one state, so this still holds. If you ever give the arrays different latencies, you'll need the per-array done bits from [REV3 Part 2].

### 6.4 Things that look like bugs but aren't

- **`$tag_rd_done` pulses in RU.** It's `$tag_resp_val`, which also pulses for writes. Every TC arc is gated by `$StateTc`, so it does nothing in RU.
- **RD right after RU.** RU's data write response arrives in RU's last cycle. In RD's first cycle `$data_resp_val` is 0, and the SRAM is ready, so RD issues its read normally.
- **The read in RD returns the refilled line.** The SRAM write in RU completes before RD's read is accepted, so RD sees the new data.

### 6.5 State control table

Fill this in before you write the code. Each row should match an equation you've written.

| State | `memreq_val` | `memresp_rdy` | `$MemrespDataReg` en | Tag write | Data write + `wben` | `wdata` sel | `valid_set` | `dirty_clr` |
|---|---|---|---|---|---|---|---|---|
| RR | ? | ? | ? | ? | ? | ? | ? | ? |
| RW | ? | ? | ? | ? | ? | ? | ? | ? |
| RU | ? | ? | ? | ? | ? | ? | ? | ? |

---

## Part 7. Tests

### 7.1 Harness changes

| Change | Why |
|---|---|
| `$ReqCnt[3:0]` → `$ReqCnt[4:0]`, and every `4'dN` compare → `5'dN` | 21 transactions don't fit in 4 bits |
| `test_sink #(.NUM_MSGS(14)...)` → `21` | |
| `$state_ok` → `($ValidBits == 16'h801f) && ($DirtyBits == 16'h0011)` | lines 3 and 4 become valid; line 4 becomes dirty |
| Cycle limit `250` → `400` | a miss takes roughly twice as long as a hit |

### 7.2 New transactions

Append these after transaction 13. Every miss is on a clean or invalid line.

| # | Request | Line | Expected response | Checks |
|---|---|---|---|---|
| 14 | read `0x30` | 3 (invalid) | rd, test 0, `10000030` | read miss, refill, word 0 |
| 15 | read `0x34` | 3 | rd, test 1, `10000034` | the whole line was refilled, not just one word |
| 16 | write `0x48` = `aaaaaaaa` | 4 (invalid) | wr, test 0, data 0 | write miss: refill then WD |
| 17 | read `0x48` | 4 | rd, test 1, `aaaaaaaa` | WD's write landed on the refilled line |
| 18 | read `0x4c` | 4 | rd, test 1, `1000004c` | the rest of the line came from memory |
| 19 | read `0x114` | 1 (clean, tag `0x01`) | rd, test 0, `10000114` | conflict miss: same index, different tag |
| 20 | read `0x14` | 1 (now tag `0x11`) | rd, test 0, `10000014` | init data never reached memory (Part 1) |

Sink entries, in the existing style:

```
            32'd14: expected = {3'd0, 8'h0e, 2'd0, 2'd0, 32'h10000030};
            32'd15: expected = {3'd0, 8'h0f, 2'd1, 2'd0, 32'h10000034};
            32'd16: expected = {3'd1, 8'h10, 2'd0, 2'd0, 32'h0};
            32'd17: expected = {3'd0, 8'h11, 2'd1, 2'd0, 32'haaaaaaaa};
            32'd18: expected = {3'd0, 8'h12, 2'd1, 2'd0, 32'h1000004c};
            32'd19: expected = {3'd0, 8'h13, 2'd0, 2'd0, 32'h10000114};
            32'd20: expected = {3'd0, 8'h14, 2'd0, 2'd0, 32'h10000014};
```

The source entries are yours to write. Use opaque `0x0e`–`0x14` to match.

### 7.3 What the log should show

For test 14:

```
MEM read:  addr=00000030 data=1000003c100000381000003410000030
SRAM 0 write: addr=3 wben=1 new=0000003
SRAM 1 write: addr=3 wben=ffff new=1000003c100000381000003410000030
SRAM 1 read:  addr=3 data=1000003c100000381000003410000030
SINK ok   msg 14: ...
```

Expected states: **I, TC ×2, RR, RW ×2, RU ×2, RD ×2, W ×3**. RW lasts 2 because of `LAT(2)`.

### 7.4 When it fails

| Symptom | Likely cause |
|---|---|
| `MEM WARNING: unsupported request addr=...` | `$memreq_addr` isn't line-aligned, or `$memreq_len` isn't 0 |
| No `MEM read:` at all, then the cycle limit | RR never raises `memreq_val`, or the RR arcs are wrong |
| `MEM read:` but the FSM sits in RW | `$memresp_rdy` isn't high in RW, or `$arc_rw_ru` checks the wrong signal |
| `SRAM 1 write` shows `wben=000f`-style in RU | the `wben` mux isn't selecting RU |
| Test 15 fails with `00000000` | only one word was written in RU (`wben`), or `$MemrespDataReg` was loaded at the wrong time |
| Test 14 passes but reports `test 1` | `$HitReg` is being recaptured after TC |
| Test 16 passes but `$DirtyBits` is wrong at the end | WD after RU isn't setting dirty, or RU's clear overrides it |
| Every state goes low (no state active) | an RU exit is missing, or an arc condition isn't exclusive. Add the one-hot check from earlier |
| Test 20 returns `cafef00d` | you're writing init data to memory, or not refilling at all |

---

## Order of work

1. Step 1, arcs and states. Run the existing 14 tests: still all pass.
2. Step 2, the memory request. Add test 14 only, and look for the `MEM read:` line.
3. Step 3, the response register.
4. Step 4, RU. Test 14 now passes end to end.
5. Tests 15–20, one or two at a time.
6. Then evict, Part 4.2 of rev 3. It reuses RR, RW and RU unchanged.

## (verify) list

- `test_mem`'s `initial` preload works in Makerchip's Verilator flow. If the first `MEM read:` shows all zeros, the preload isn't running.
- The memory holds `memresp_val` until `rdy`. If you later swap in a different memory model, check whether it does the same; the lab's test memory does, with optional random delays.
