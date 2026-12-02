\m5_TLV_version 1d: tl-x.org
\m5
   use(m5-1.0)
   var(TypeRead,  3'd0)
   var(TypeWrite, 3'd1)
   var(TypeInit,  3'd2)
\SV
   // TEST MODULES (must stay above m5_makerchip_module)

   // Synchronous SRAM with a val/rdy request and a pulsed response.
   //   W   : word width in bits
   //   D   : number of words
   //   NB  : write-enable lanes (1 = full write, 16 = byte write for 128b)
   //   LAT : cycles from request accept to resp_val (1 or more)
   // Reads and writes both answer with a one-cycle resp_val pulse.
   // rdata holds its value until the next read completes.
   // There is no resp_rdy: the requester must always take the response.
   // req_rdy is low while busy and during the response cycle, so a
   // req_val held high by an FSM state is not accepted twice.
   module sram_test #(parameter W = 28, parameter D = 16,
                      parameter NB = 1, parameter LAT = 1,
                      parameter ID = 0) (
      input  logic                 clk,
      input  logic                 reset,
      input  logic                 req_val,
      output logic                 req_rdy,
      input  logic                 req_wen,
      input  logic [$clog2(D)-1:0] addr,
      input  logic [W-1:0]         wdata,
      input  logic [NB-1:0]        wben,
      output logic                 resp_val,
      output logic [W-1:0]         rdata
   );
      localparam LW = W / NB;   // bits per write-enable lane

      logic [W-1:0] mem [D];
      logic [W-1:0] merged, pend_data;
      logic         busy, pend_read;
      logic [7:0]   cnt;
      logic         accept;

      assign req_rdy = !busy && !resp_val;
      assign accept  = req_val && req_rdy && !reset;

      // Word as it will look after this write.
      always_comb begin
         merged = mem[addr];
         for (int i = 0; i < NB; i++)
            if (wben[i]) merged[i*LW +: LW] = wdata[i*LW +: LW];
      end

      always_ff @(posedge clk) begin
         if (reset) begin
            busy      <= 1'b0;
            pend_read <= 1'b0;
            cnt       <= 8'd0;
            resp_val  <= 1'b0;
         end else begin
            resp_val <= 1'b0;
            if (accept) begin
               if (req_wen) begin
                  mem[addr] <= merged;
                  $display("SRAM %0d write: addr=%0d wben=%h new=%h", ID, addr, wben, merged);
               end else begin
                  $display("SRAM %0d read:  addr=%0d data=%h", ID, addr, mem[addr]);
               end
               if (LAT == 1) begin
                  resp_val <= 1'b1;
                  if (!req_wen) rdata <= mem[addr];
               end else begin
                  busy      <= 1'b1;
                  cnt       <= 8'(LAT - 1);
                  pend_read <= !req_wen;
                  pend_data <= mem[addr];
               end
            end else if (busy) begin
               cnt <= cnt - 8'd1;
               if (cnt == 8'd1) begin
                  busy     <= 1'b0;
                  resp_val <= 1'b1;
                  if (pend_read) rdata <= pend_data;
               end
            end
         end
      end
   endmodule

   // Test sink for the cacheresp channel (47-bit message).
   //   NUM_MSGS : responses to receive before done goes high
   //   DELAY    : cycles to stall each response (exercises W -> W)
   // Edit expected() to list the responses you expect, in order.
   // Message: type[46:44] opaque[43:36] test[35:34] len[33:32] data[31:0]
   module test_sink #(parameter NUM_MSGS = 3, parameter DELAY = 0) (
      input  logic        clk,
      input  logic        reset,
      input  logic        val,
      output logic        rdy,
      input  logic [46:0] msg,
      output logic        done,
      output logic        fail
   );
      logic [31:0] count;
      logic [7:0]  wait_cnt;
      logic [46:0] exp_msg;

      function automatic logic [46:0] expected(input logic [31:0] i);
         case (i)
            //                 type  opaque test  len   data
            32'd0: expected = {3'd2, 8'h00, 2'd0, 2'd0, 32'h0};        // init 0x00
            32'd1: expected = {3'd0, 8'h01, 2'd1, 2'd0, 32'hdeadbeef}; // read 0x00 hit
            32'd2: expected = {3'd2, 8'h02, 2'd0, 2'd0, 32'h0};        // init 0x14
            32'd3: expected = {3'd0, 8'h03, 2'd1, 2'd0, 32'hcafef00d}; // read 0x14 hit
            32'd4: expected = {3'd2, 8'h04, 2'd0, 2'd0, 32'h0};        // init 0xf8
            32'd5: expected = {3'd0, 8'h05, 2'd1, 2'd0, 32'h12345678}; // read 0xf8 hit
            32'd6: expected = {3'd2, 8'h06, 2'd0, 2'd0, 32'h0};        // init 0x2c
            32'd7: expected = {3'd0, 8'h07, 2'd1, 2'd0, 32'h0badf00d}; // read 0x2c hit
            32'd8: expected = {3'd1, 8'h08, 2'd1, 2'd0, 32'h0};        // write 0x04 hit (clean)
            32'd9: expected = {3'd0, 8'h09, 2'd1, 2'd0, 32'h11111111}; // read 0x04: new word
            32'd10: expected = {3'd0, 8'h0a, 2'd1, 2'd0, 32'hdeadbeef}; // read 0x00: unchanged
            32'd11: expected = {3'd1, 8'h0b, 2'd1, 2'd0, 32'h0};       // write 0x00 hit (dirty)
            32'd12: expected = {3'd0, 8'h0c, 2'd1, 2'd0, 32'h22222222}; // read 0x00: new word
            32'd13: expected = {3'd0, 8'h0d, 2'd1, 2'd0, 32'h11111111}; // read 0x04: unchanged
            32'd14: expected = {3'd0, 8'h0e, 2'd0, 2'd0, 32'h10000030};
            32'd15: expected = {3'd0, 8'h0f, 2'd1, 2'd0, 32'h10000034};
            32'd16: expected = {3'd1, 8'h10, 2'd0, 2'd0, 32'h0};
            32'd17: expected = {3'd0, 8'h11, 2'd1, 2'd0, 32'haaaaaaaa};
            32'd18: expected = {3'd0, 8'h12, 2'd1, 2'd0, 32'h1000004c};
            32'd19: expected = {3'd0, 8'h13, 2'd0, 2'd0, 32'h10000114};
            32'd20: expected = {3'd0, 8'h14, 2'd0, 2'd0, 32'h10000014};
            32'd21: expected = {3'd0, 8'h15, 2'd0, 2'd0, 32'h10000148};
            32'd22: expected = {3'd0, 8'h16, 2'd0, 2'd0, 32'haaaaaaaa};
            32'd23: expected = {3'd1, 8'h17, 2'd0, 2'd0, 32'h0};
            32'd24: expected = {3'd0, 8'h18, 2'd1, 2'd0, 32'h10000104};
            32'd25: expected = {3'd0, 8'h19, 2'd0, 2'd0, 32'h22222222};
            32'd26: expected = {3'd0, 8'h1a, 2'd1, 2'd0, 32'h11111111};
            32'd27: expected = {3'd0, 8'h1b, 2'd0, 2'd0, 32'hbbbbbbbb};

            default: expected = {3'd2, 8'h00, 2'd0, 2'd0, 32'h0}; // init resp
         endcase
      endfunction

      assign exp_msg = expected(count);
      assign rdy     = (wait_cnt == 8'd0);
      assign done    = (count >= NUM_MSGS);

      always_ff @(posedge clk) begin
         if (reset) begin
            count    <= 32'd0;
            wait_cnt <= 8'(DELAY);
            fail     <= 1'b0;
         end else if (val && rdy) begin
            wait_cnt <= 8'(DELAY);
            count    <= count + 32'd1;
            if (!done) begin
               if (msg != exp_msg) begin
                  fail <= 1'b1;
                  $display("SINK FAIL msg %0d: got      type=%0d opq=%h test=%0d len=%0d data=%h",
                           count, msg[46:44], msg[43:36], msg[35:34], msg[33:32], msg[31:0]);
                  $display("SINK FAIL msg %0d: expected type=%0d opq=%h test=%0d len=%0d data=%h",
                           count, exp_msg[46:44], exp_msg[43:36], exp_msg[35:34],
                           exp_msg[33:32], exp_msg[31:0]);
               end else begin
                  $display("SINK ok   msg %0d: %h", count, msg);
               end
            end
         end else if (val) begin
            wait_cnt <= wait_cnt - 8'd1;
         end
      end
   endmodule

   // Test memory for the memreq/memresp channels (one 16B line per request).
   //   LAT   : cycles from request accept to memresp_val (1 or more)
   //   LINES : lines of storage; addresses 0 .. LINES*16-1 are backed
   // memreq  : type[174:172] opaque[171:164] addr[163:132] len[131:128] data[127:0]
   // memresp : type[144:142] opaque[141:134] test[133:132] len[131:128] data[127:0]
   // Preload: the word at byte address A holds 32'h1000_0000 + A, so the
   // expected data for any address is easy to work out by hand.
   // Reads return the line; writes store the line and return data = 0.
   // One request at a time. memresp is held until memresp_rdy.
   // Only len = 0 (full line) and line-aligned addresses are supported.
   module test_mem #(parameter LAT = 2, parameter LINES = 256) (
      input  logic         clk,
      input  logic         reset,
      input  logic         memreq_val,
      output logic         memreq_rdy,
      input  logic [174:0] memreq_msg,
      output logic         memresp_val,
      input  logic         memresp_rdy,
      output logic [144:0] memresp_msg
   );
      logic [127:0] mem [LINES];
      logic [2:0]   req_type, r_type;
      logic [7:0]   r_opaque;
      logic [31:0]  req_addr;
      logic [3:0]   req_len, r_len;
      logic [127:0] req_data, r_data;
      logic [$clog2(LINES)-1:0] line;
      logic         busy, accept;
      logic [7:0]   cnt;

      initial begin
         for (int i = 0; i < LINES; i++)
            for (int w = 0; w < 4; w++)
               mem[i][w*32 +: 32] = 32'h1000_0000 + 32'(i*16 + w*4);
      end

      assign req_type = memreq_msg[174:172];
      assign req_addr = memreq_msg[163:132];
      assign req_len  = memreq_msg[131:128];
      assign req_data = memreq_msg[127:0];
      assign line     = req_addr[$clog2(LINES)+3:4];

      assign memreq_rdy  = !busy && !memresp_val && !reset;
      assign accept      = memreq_val && memreq_rdy;
      assign memresp_msg = {r_type, r_opaque, 2'b0, r_len, r_data};

      always_ff @(posedge clk) begin
         if (reset) begin
            busy        <= 1'b0;
            cnt         <= 8'd0;
            memresp_val <= 1'b0;
         end else begin
            if (memresp_val && memresp_rdy) memresp_val <= 1'b0;
            if (accept) begin
               if (req_len != 4'd0 || req_addr[3:0] != 4'd0 || (req_addr >> 4) >= LINES)
                  $display("MEM WARNING: unsupported request addr=%h len=%0d", req_addr, req_len);
               r_type   <= req_type;
               r_opaque <= memreq_msg[171:164];
               r_len    <= req_len;
               if (req_type == 3'd1) begin
                  mem[line] <= req_data;
                  r_data    <= 128'b0;
                  $display("MEM write: addr=%h data=%h", req_addr, req_data);
               end else begin
                  r_data    <= mem[line];
                  if (req_type != 3'd0)
                     $display("MEM WARNING: type %0d treated as read", req_type);
                  $display("MEM read:  addr=%h data=%h", req_addr, mem[line]);
               end
               if (LAT == 1) begin
                  memresp_val <= 1'b1;
               end else begin
                  busy <= 1'b1;
                  cnt  <= 8'(LAT - 1);
               end
            end else if (busy) begin
               cnt <= cnt - 8'd1;
               if (cnt == 8'd1) begin
                  busy        <= 1'b0;
                  memresp_val <= 1'b1;
               end
            end
         end
      end
   endmodule

   m5_makerchip_module
\TLV
   `BOGUS_USE($cachereq_rdy $data_req_rdy $memreq_rdy $memreq_val $tag_req_rdy /fsm$StateEp $memresp_opaque $memresp_type $memresp_test $memresp_len $memresp_data)
   // CONSTANTS/IO
   $reset = *reset;

   $Error <= /top$reset ? 1'b0 : ($Error || (/fsm$StateTc && $is_other));
   //   input sigs
   $cachereq_val = 1'b1;
   $cachereq_rdy = /fsm$StateI;
   $memresp_rdy = /fsm$StateEw || /fsm$StateRw;
   $cacheresp_val = /fsm$StateW;
   $memreq_val = /fsm$StateEr || /fsm$StateRr;


   //    cachereq - test source, data is 4B (one word)
   $ReqCnt[4:0] <= $reset ? 5'd0 : /fsm$arc_i_tc ? $ReqCnt + 5'd1 : $ReqCnt;
   //each init is followed by a read of the same word (one word per mux position)
   //                                        type         opaque addr    len   data
   $cachereq_msg[76:0] = ($ReqCnt == 5'd0) ? {m5_TypeInit, 8'h00, 32'h000, 2'b0, 32'hdeadbeef} :
                         ($ReqCnt == 5'd1) ? {m5_TypeRead, 8'h01, 32'h000, 2'b0, 32'h0} :
                         ($ReqCnt == 5'd2) ? {m5_TypeInit, 8'h02, 32'h014, 2'b0, 32'hcafef00d} :
                         ($ReqCnt == 5'd3) ? {m5_TypeRead, 8'h03, 32'h014, 2'b0, 32'h0} :
                         ($ReqCnt == 5'd4) ? {m5_TypeInit, 8'h04, 32'h0f8, 2'b0, 32'h12345678} :
                         ($ReqCnt == 5'd5) ? {m5_TypeRead, 8'h05, 32'h0f8, 2'b0, 32'h0} :
                         ($ReqCnt == 5'd6) ? {m5_TypeInit, 8'h06, 32'h02c, 2'b0, 32'h0badf00d} :
                         ($ReqCnt == 5'd7) ? {m5_TypeRead, 8'h07, 32'h02c, 2'b0, 32'h0} :
                         ($ReqCnt == 5'd8) ? {m5_TypeWrite, 8'h08, 32'h004, 2'b0, 32'h11111111} :
                         ($ReqCnt == 5'd9) ? {m5_TypeRead, 8'h09, 32'h004, 2'b0, 32'h0} :
                         ($ReqCnt == 5'd10) ? {m5_TypeRead, 8'h0a, 32'h000, 2'b0, 32'h0} :
                         ($ReqCnt == 5'd11) ? {m5_TypeWrite, 8'h0b, 32'h000, 2'b0, 32'h22222222} :
                         ($ReqCnt == 5'd12) ? {m5_TypeRead, 8'h0c, 32'h000, 2'b0, 32'h0} :
                         ($ReqCnt == 5'd13) ? {m5_TypeRead, 8'h0d, 32'h004, 2'b0, 32'h0} :
                         ($ReqCnt == 5'd14) ? {m5_TypeRead, 8'h0e, 32'h030, 2'b0, 32'h0}:
                         ($ReqCnt == 5'd15) ? {m5_TypeRead, 8'h0f, 32'h034, 2'b0, 32'h0}:
                         ($ReqCnt == 5'd16) ? {m5_TypeWrite, 8'h10, 32'h048, 2'b0, 32'haaaaaaaa}:
                         ($ReqCnt == 5'd17) ? {m5_TypeRead, 8'h11, 32'h048, 2'b0, 32'h0}:
                         ($ReqCnt == 5'd18) ? {m5_TypeRead, 8'h12, 32'h04c, 2'b0, 32'h0}:
                         ($ReqCnt == 5'd19) ? {m5_TypeRead, 8'h13, 32'h114, 2'b0, 32'h0}:
                         ($ReqCnt == 5'd20) ? {m5_TypeRead, 8'h14, 32'h014, 2'b0, 32'h0}:
                         ($ReqCnt == 5'd21) ? {m5_TypeRead, 8'h15, 32'h148, 2'b0, 32'h0}:
                         ($ReqCnt == 5'd22) ? {m5_TypeRead, 8'h16, 32'h048, 2'b0, 32'h0}:
                         ($ReqCnt == 5'd23) ? {m5_TypeWrite, 8'h17, 32'h100, 2'b0, 32'hbbbbbbbb}:
                         ($ReqCnt == 5'd24) ? {m5_TypeRead, 8'h18, 32'h104, 2'b0, 32'h0}:
                         ($ReqCnt == 5'd25) ? {m5_TypeRead, 8'h19, 32'h000, 2'b0, 32'h0}:
                         ($ReqCnt == 5'd26) ? {m5_TypeRead, 8'h1a, 32'h004, 2'b0, 32'h0}:
                         {m5_TypeRead, 8'h1b, 32'h100, 2'b0, 32'h0};
   $cachereq_type[2:0] = $cachereq_msg[76:74];
   $cachereq_opaque[7:0] = $cachereq_msg[73:66];
   $cachereq_addr[31:0] = $cachereq_msg[65:34];
   $cachereq_len[1:0] = $cachereq_msg[33:32];
   $cachereq_data[31:0] = $cachereq_msg[31:0];
   $cachereq_en = /fsm$StateI;

   //    memresp - test memory, data is 16B (one cache line)
   $memresp_type[2:0] = $memresp_msg[144:142];
   $memresp_opaque[7:0] = $memresp_msg[141:134];
   $memresp_test[1:0] = $memresp_msg[133:132];
   $memresp_len[3:0] = $memresp_msg[131:128];
   $memresp_data[127:0] = $memresp_msg[127:0];

   //  output sigs
   //    memreq - test memory, data is 16B (one cache line)
   $memreq_msg[174:0] = {$memreq_type, $memreq_opaque, $memreq_addr, $memreq_len, $memreq_data};
   $memreq_type[2:0] = /fsm$StateEr ? m5_TypeWrite :
                       /fsm$StateRr ? m5_TypeRead :
                       3'b0;
   $memreq_opaque[7:0] = 8'h00;
   $memreq_addr[31:0] = /fsm$StateEr ? $EvictAddrReg :
                        /fsm$StateRr ? {$addr_tag, 4'b0} :
                        32'h0;
   $memreq_len[3:0] = 4'd0;              // 0 = full 16B line
   $memreq_data[127:0] = $ReadDataReg;

   //CACHE
   //  hold registers
   $CachereqTypeReg[2:0] <= $cachereq_en ? $cachereq_type : $CachereqTypeReg;
   $CachereqOpaqueReg[7:0] <= $cachereq_en ? $cachereq_opaque: $CachereqOpaqueReg;
   $CachereqAddrReg[31:0] <= $cachereq_en ? $cachereq_addr : $CachereqAddrReg;
   $CachereqLenReg[1:0] <= $cachereq_en ? $cachereq_len : $CachereqLenReg;
   $CachereqDataReg[31:0] <= $cachereq_en ? $cachereq_data : $CachereqDataReg;
   $MemrespDataReg[127:0] <= /fsm$arc_rw_ru ? $memresp_data : $MemrespDataReg;
   $EvictAddrReg[31:0] <= /fsm$arc_tc_ep ? {$stored_tag, 4'b0} : $EvictAddrReg;

   /fsm
      //FSM arcs
      $arc_i_i = $StateI && !/top$cachereq_val;
      $arc_i_tc = $StateI && /top$cachereq_val;
      $arc_tc_tc = $StateTc && (/top$is_read || /top$is_write) && !/top$tag_rd_done;
      $arc_tc_in = $StateTc && /top$is_init;
      $arc_tc_rd = $StateTc && /top$is_rd_hit && /top$tag_rd_done;
      $arc_tc_wd = $StateTc && /top$is_wr_hit && /top$tag_rd_done;
      $arc_tc_ep = $StateTc && /top$is_miss && /top$line_dirty && /top$tag_rd_done;
      $arc_tc_rr = $StateTc && /top$is_miss && !/top$line_dirty && /top$tag_rd_done;
      $arc_in_w = $StateIn && /top$both_wrs_done;
      $arc_in_in = $StateIn && !/top$both_wrs_done;
      $arc_rd_rd = $StateRd && !/top$data_rd_done;
      $arc_rd_w = $StateRd && /top$data_rd_done;
      $arc_wd_wd = $StateWd && !/top$data_wr_done;
      $arc_wd_w = $StateWd && /top$data_wr_done;
      $arc_w_w = $StateW && !/top$cacheresp_rdy;
      $arc_w_i = $StateW && /top$cacheresp_rdy;
      $arc_tc_w = $StateTc && /top$is_other;
      $arc_rr_rr = $StateRr && !/top$memreq_rdy;
      $arc_rr_rw = $StateRr && /top$memreq_rdy;
      $arc_rw_rw = $StateRw && !/top$memresp_val;
      $arc_rw_ru = $StateRw && /top$memresp_val;
      $arc_ru_ru = $StateRu && !/top$both_wrs_done;
      $arc_ru_rd = $StateRu && /top$both_wrs_done && /top$is_read;
      $arc_ru_wd = $StateRu && /top$both_wrs_done && /top$is_write;
      $arc_ep_ep = $StateEp && !/top$data_rd_done;
      $arc_ep_er = $StateEp && /top$data_rd_done;
      $arc_er_er = $StateEr && !/top$memreq_rdy;
      $arc_er_ew = $StateEr && /top$memreq_rdy;
      $arc_ew_ew = $StateEw && !/top$memresp_val;
      $arc_ew_rr = $StateEw && /top$memresp_val;
      //  FSM state flags
      $StateI <= /top$reset ? 1'b1 : ($arc_w_i || $arc_i_i);
      $StateTc <= /top$reset ? 1'b0 : ($arc_i_tc || $arc_tc_tc);
      $StateIn <= /top$reset ? 1'b0 : ($arc_tc_in || $arc_in_in);
      $StateRd <= /top$reset ? 1'b0 : ($arc_tc_rd || $arc_rd_rd || $arc_ru_rd);
      $StateWd <= /top$reset ? 1'b0 : ($arc_tc_wd || $arc_wd_wd || $arc_ru_wd);
      $StateEp <= /top$reset ? 1'b0 : ($arc_tc_ep || $arc_ep_ep);
      $StateEr <= /top$reset ? 1'b0 : ($arc_ep_er || $arc_er_er);
      $StateEw <= /top$reset ? 1'b0: ($arc_er_ew || $arc_ew_ew);
      $StateRr <= /top$reset ? 1'b0 : ($arc_tc_rr || $arc_rr_rr || $arc_ew_rr);
      $StateRw <= /top$reset ? 1'b0 : ($arc_rr_rw || $arc_rw_rw);
      $StateRu <= /top$reset ? 1'b0 : ($arc_rw_ru || $arc_ru_ru);
      $StateW <= /top$reset ? 1'b0 : ($arc_w_w || $arc_wd_w || $arc_rd_w || $arc_in_w || $arc_tc_w);

   $is_rd_hit = $hit && $is_read;
   $is_wr_hit = $hit && $is_write;
   $hit = $line_valid && ($stored_tag == $addr_tag);
   $is_miss = ($is_read || $is_write) && !$hit;
   $is_init = $CachereqTypeReg == m5_TypeInit;
   $is_write = $CachereqTypeReg == m5_TypeWrite;
   $is_read = $CachereqTypeReg == m5_TypeRead;
   $is_other = !($is_init || $is_read || $is_write);

   //  valid bits: one flop per line, set when an init (later: refill) completes
   $valid_set = (/fsm$StateIn || /fsm$StateRu) && $both_wrs_done;
   $ValidBits[15:0] <= $reset ? 16'b0 :
                       $valid_set ? ($ValidBits | (16'b1 << $idx)) : $ValidBits;
   $line_valid = ($ValidBits & (16'b1 << $idx)) != 16'b0;
   //  hit flag: captured once, in the TC cycle the tag read returns
   $HitReg <= $reset ? 1'b0 :
              (/fsm$StateTc && $tag_rd_done) ? $hit : $HitReg;

   //  dirty bits: set when a write hit's data write completes, cleared by init
   //  (later: also cleared by refill)
   $dirty_set = $data_wr_done;
   $dirty_clr = $valid_set;
   $DirtyBits[15:0] <= $reset ? 16'b0 :
                       $dirty_set ? ($DirtyBits | (16'b1 << $idx)) :
                       $dirty_clr ? ($DirtyBits & ~(16'b1 << $idx)) : $DirtyBits;
   $line_dirty = ($DirtyBits & (16'b1 << $idx)) != 16'b0;
   //  invariant: a line can only be dirty if it is valid
   $dirty_err = ($DirtyBits & ~$ValidBits) != 16'b0;
   $addr_tag[27:0] = $CachereqAddrReg[31:4];


   // TEST HARNESS
   // SRAM request wiring. Covers init (IN writes), the tag read in TC
   // the data read in RD and the data write in WD. The tag array is not
   // written on a write hit. IN and WD share the word write data/wben.
   $idx[3:0] = $CachereqAddrReg[7:4];
   $tag_req_val = (/fsm$StateTc && ($is_read || $is_write)) || /fsm$StateIn || /fsm$StateRu;
   $tag_req_wen = /fsm$StateIn || /fsm$StateRu;
   $data_req_val = /fsm$StateIn || /fsm$StateRd || /fsm$StateWd || /fsm$StateRu || /fsm$StateEp;
   $data_req_wen = /fsm$StateIn || /fsm$StateWd || /fsm$StateRu;
   $data_wdata[127:0] = /fsm$StateRu ? $MemrespDataReg : {4{$CachereqDataReg}};
   $data_wben[15:0] = /fsm$StateRu ? 16'hffff : 16'h000f << {$CachereqAddrReg[3:2], 2'b00};

   // SRAM completion, replacing the old stubs. Both arrays must use the
   // same LAT, since there are no per-array done bits yet.
   $tag_rd_done = $tag_resp_val;
   $both_wrs_done = $tag_resp_val && $data_resp_val;
   $data_rd_done = (/fsm$StateRd || /fsm$StateEp) && $data_resp_val;
   $data_wr_done = /fsm$StateWd && $data_resp_val;

   // Read data register and word select (addr[3:2] picks the word).
   $ReadDataReg[127:0] <= $data_rd_done ? $data_rdata : $ReadDataReg;
   $read_word[31:0] = ($CachereqAddrReg[3:2] == 2'd0) ? $ReadDataReg[31:0] :
                      ($CachereqAddrReg[3:2] == 2'd1) ? $ReadDataReg[63:32] :
                      ($CachereqAddrReg[3:2] == 2'd2) ? $ReadDataReg[95:64] :
                                                        $ReadDataReg[127:96];

   // Response message. Init: test = 0, data = 0. Read: test = HitReg,
   // data = word. Write: test = HitReg, data = 0.
   $cacheresp_test[1:0] = ($is_read || $is_write) ? {1'b0, $HitReg} : 2'b0;
   $cacheresp_data[31:0] = $is_read ? $read_word : 32'b0;
   $cacheresp_msg[46:0] = {$CachereqTypeReg, $CachereqOpaqueReg, $cacheresp_test,
                           $CachereqLenReg, $cacheresp_data};

   \SV_plus
      sram_test #(.W(28), .D(16), .NB(1), .LAT(1), .ID(0)) tag_array (
         .clk(clk), .reset(reset),
         .req_val($tag_req_val), .req_rdy($$tag_req_rdy),
         .req_wen($tag_req_wen), .addr($idx),
         .wdata($addr_tag), .wben(1'b1),
         .resp_val($$tag_resp_val), .rdata($$stored_tag[27:0]));

      sram_test #(.W(128), .D(16), .NB(16), .LAT(1), .ID(1)) data_array (
         .clk(clk), .reset(reset),
         .req_val($data_req_val), .req_rdy($$data_req_rdy),
         .req_wen($data_req_wen), .addr($idx),
         .wdata($data_wdata), .wben($data_wben),
         .resp_val($$data_resp_val), .rdata($$data_rdata[127:0]));

      test_sink #(.NUM_MSGS(28), .DELAY(2)) sink (
         .clk(clk), .reset(reset),
         .val($cacheresp_val), .rdy($$cacheresp_rdy),
         .msg($cacheresp_msg),
         .done($$sink_done), .fail($$sink_fail));

      test_mem #(.LAT(2), .LINES(256)) mem (
         .clk(clk), .reset(reset),
         .memreq_val($memreq_val), .memreq_rdy($$memreq_rdy),
         .memreq_msg($memreq_msg),
         .memresp_val($$memresp_val), .memresp_rdy($memresp_rdy),
         .memresp_msg($$memresp_msg[144:0]));

   // Success Condition: every dirty line gets evicted and refilled clean
   $state_ok = ($ValidBits == 16'h801f) && ($DirtyBits == 16'h0000);

   // Assert these to end simulation (before the cycle limit).
   *passed = $sink_done && !$sink_fail && !$Error && $state_ok;
   *failed = $Error || $sink_fail || $dirty_err || ($sink_done && !$state_ok) ||
             (*cyc_cnt > 400);
\SV
   endmodule
