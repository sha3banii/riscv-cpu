`timescale 1ns/1ps
// The whole user design in Icarus Verilog, which knows unknown values (Verilator does not): reports the first
// unknown data that the accelerator writes, and a wrong or unknown answer. Unknown data in vww's first pass is right: it also
// computes rows above the image, from memory nobody has written, and overwrites them. Like Caravel's firmware: load, start, wait, stop, for each of PASSES parts.
module tb;
 reg wb=0,ck=0,rst=1; always #12.5 wb=~wb; always #12.5 ck=~ck;
 reg stb=0,we=0; reg [31:0] adr=0,dw=0; wire ack; wire [31:0] dr; wire [37:0] io; reg [31:0] q,st;
 user_project_wrapper dut(.wb_clk_i(wb),.wb_rst_i(rst),.wbs_stb_i(stb),.wbs_cyc_i(stb),.wbs_we_i(we),.wbs_sel_i(4'hF),.wbs_adr_i(adr),.wbs_dat_i(dw),
  .wbs_ack_o(ack),.wbs_dat_o(dr),.la_data_in(128'b0),.la_data_out(),.la_oenb(128'b0),.io_in(38'b0),.io_out(io),.io_oeb(),.analog_io(),.user_clock2(ck),.user_irq());
 task bus(input w,input [31:0] a,input [31:0] d); begin @(posedge wb); #1; adr=32'h30000000+a;dw=d;we=w;stb=1;
  @(posedge wb); while(ack!==1) @(posedge wb); q=dr; #1 stb=0;we=0; end endtask
 reg [31:0] im[0:4095]; reg [47:0] ld[0:16383], x[0:6911]; reg [31:0] want[0:3];
 integer i,s,n,xi=0,errors=0,cyc=0; reg xw=0;
 always @(posedge ck) if (!xw && `AC.memb_v_o===1 && `AC.memb_we_o===1 && ^`AC.memb_wdata_o===1'bx) begin
   xw=1; $display("unknown data written: pass %0d, address %h, data %h, state %0d", s,{`AC.memb_addr_o,3'b0},`AC.memb_wdata_o,`AC.state); $fflush; if ($test$plusargs("stop")) $finish; end
 integer t=0; always @(posedge ck) begin t=t+1; if (t%10000==0) begin $display("  clock %0d, pass %0d",t,s); $fflush; end end
 initial begin $readmemh("imem.hex",im); $readmemh("load.hex",ld); if (`XW>0) $readmemh("x.hex",x); $readmemh("want32.hex",want);
  repeat(5)@(posedge wb); #1 rst=0; repeat(5)@(posedge wb); bus(1,0,0);
  for(i=0;i<`IW;i=i+1) bus(1,32'h10000+4*i,im[i]);
  for(i=0;i<`LW;i=i+1) bus(1,32'h20000+ld[i][47:32],ld[i][31:0]);
  for(s=0;s<`PASSES;s=s+1) begin
   n = `XW==0 ? 0 : s==0 ? 648 : s==11 ? 504 : 576;
   for(i=0;i<n;i=i+1) begin bus(1,32'h20000+x[xi][47:32],x[xi][31:0]); xi=xi+1; end
   bus(1,0,1); st=0; i=0; while(st[1]!==1 && i<30000) begin bus(0,4,0); st=q; i=i+1; end
   if (st[3:1]!==3'b001) begin $display("FAIL pass %0d: status %b",s,st[3:0]); $finish; end
   bus(1,0,0); bus(0,8,0); cyc=cyc+q; $display("pass %0d: %0d cycles",s,q); $fflush;
  end
  bus(0,32'h2FFC0,0); if ((q&want[1])!==want[0]) errors=errors+1; $display("answer %h, expected %h; %0d cycles",q&want[1],want[0],cyc);
  if (errors==0) $display("ALL TESTS PASSED"); else $display("%0d ERROR(S)",errors); $finish; end
endmodule
